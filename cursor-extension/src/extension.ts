import * as vscode from 'vscode';
import WebSocket from 'ws';

const IPC_URL = process.env.CURSOR_REMOTE_IPC_URL ?? 'ws://127.0.0.1:48722';
const HTTP_URL = process.env.CURSOR_REMOTE_HTTP_URL ?? 'http://127.0.0.1:48721';

let socket: WebSocket | undefined;
let statusBar: vscode.StatusBarItem;

function connectToDaemon(): void {
  if (socket && (socket.readyState === WebSocket.OPEN || socket.readyState === WebSocket.CONNECTING)) {
    return;
  }

  socket = new WebSocket(IPC_URL);
  socket.on('open', () => {
    statusBar.text = '$(radio-tower) Cursor Remote';
    statusBar.tooltip = 'Connected to Cursor Remote Desktop Companion';
    publishWorkspaces();
    publishDiagnostics();
  });

  socket.on('message', async (raw) => {
    try {
      const msg = JSON.parse(raw.toString('utf8')) as {
        type: string;
        command?: string;
        prompt?: string;
      };
      if (msg.type === 'ide.command') {
        await handleIdeCommand(msg.command ?? '');
      } else if (msg.type === 'ide.agentPrompt' && msg.prompt) {
        await vscode.env.clipboard.writeText(msg.prompt);
        void vscode.window.setStatusBarMessage('Cursor Remote: Received mobile prompt', 4000);
      }
    } catch {
      // Ignore malformed commands.
    }
  });

  socket.on('close', () => {
    statusBar.text = '$(plug) Cursor Remote (Offline)';
    setTimeout(connectToDaemon, 5000);
  });

  socket.on('error', () => {
    // Close event handles reconnect.
  });
}

function sendIpc(payload: Record<string, unknown>): void {
  if (socket?.readyState === WebSocket.OPEN) {
    socket.send(JSON.stringify(payload));
  }
}

function publishWorkspaces(): void {
  for (const folder of vscode.workspace.workspaceFolders ?? []) {
    sendIpc({ type: 'ide.workspaceOpened', workspacePath: folder.uri.fsPath });
  }
}

function publishDiagnostics(): void {
  const root = vscode.workspace.workspaceFolders?.[0]?.uri.fsPath;
  if (!root) return;
  const items: Array<Record<string, unknown>> = [];
  for (const [uri, diags] of vscode.languages.getDiagnostics()) {
    for (const d of diags.slice(0, 50)) {
      items.push({
        id: `${uri.fsPath}:${d.range.start.line}:${d.range.start.character}`,
        filePath: vscode.workspace.asRelativePath(uri),
        line: d.range.start.line + 1,
        column: d.range.start.character + 1,
        severity:
          d.severity === vscode.DiagnosticSeverity.Error
            ? 'error'
            : d.severity === vscode.DiagnosticSeverity.Warning
              ? 'warning'
              : 'info',
        source: d.source ?? 'cursor',
        message: d.message,
      });
    }
  }
  sendIpc({ type: 'ide.diagnostics', workspacePath: root, items: items.slice(0, 200) });
}

async function handleIdeCommand(command: string): Promise<void> {
  switch (command) {
    case 'saveAll':
      await vscode.workspace.saveAll();
      break;
    case 'format':
      await vscode.commands.executeCommand('editor.action.formatDocument');
      break;
    case 'build':
      await vscode.commands.executeCommand('workbench.action.tasks.build');
      break;
    case 'test':
      await vscode.commands.executeCommand('workbench.action.tasks.test');
      break;
    case 'reloadWindow':
      await vscode.commands.executeCommand('workbench.action.reloadWindow');
      break;
  }
}

export function activate(context: vscode.ExtensionContext): void {
  statusBar = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 100);
  statusBar.command = 'cursorRemote.showPairing';
  statusBar.text = '$(sync~spin) Cursor Remote';
  statusBar.show();

  context.subscriptions.push(
    statusBar,
    vscode.commands.registerCommand('cursorRemote.showPairing', async () => {
      try {
        const res = await fetch(`${HTTP_URL}/pairing`);
        const data = (await res.json()) as { pairingCode: string; lanUrl: string; fingerprint: string };
        void vscode.window.showInformationMessage(
          `Cursor Remote Pairing Code: ${data.pairingCode} (${data.lanUrl}) · Key ${data.fingerprint}`
        );
      } catch {
        void vscode.window.showWarningMessage('Cursor Remote Desktop Companion is not running on port 48721.');
      }
    }),
    vscode.commands.registerCommand('cursorRemote.reconnect', () => connectToDaemon()),
    vscode.languages.onDidChangeDiagnostics(() => publishDiagnostics()),
    vscode.workspace.onDidChangeWorkspaceFolders(() => publishWorkspaces())
  );

  connectToDaemon();
}

export function deactivate(): void {
  socket?.close();
}

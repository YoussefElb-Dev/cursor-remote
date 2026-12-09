import * as vscode from 'vscode';

const BRIDGE_HTTP = process.env.POCKETIDE_BRIDGE_HTTP ?? 'http://127.0.0.1:49201';

let statusItem: vscode.StatusBarItem;

async function pushWorkspaceSnapshot(): Promise<void> {
  const openFiles = vscode.window.tabGroups.all
    .flatMap((g) => g.tabs)
    .map((t) => (t.input as { uri?: vscode.Uri } | undefined)?.uri?.fsPath)
    .filter((p): p is string => Boolean(p));

  const diagnostics: Array<Record<string, unknown>> = [];
  for (const [uri, list] of vscode.languages.getDiagnostics()) {
    for (const d of list.slice(0, 40)) {
      diagnostics.push({
        file: vscode.workspace.asRelativePath(uri),
        line: d.range.start.line + 1,
        column: d.range.start.character + 1,
        severity: d.severity === vscode.DiagnosticSeverity.Error ? 'error' : 'warning',
        message: d.message,
        source: d.source ?? 'cursor',
      });
    }
  }

  try {
    await fetch(`${BRIDGE_HTTP}/extension/ipc`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ open_files: openFiles, diagnostics: diagnostics.slice(0, 200) }),
    });
    statusItem.text = '$(radio-tower) PocketIDE';
  } catch {
    statusItem.text = '$(plug) PocketIDE (Offline)';
  }
}

export function activate(context: vscode.ExtensionContext): void {
  statusItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 100);
  statusItem.command = 'pocketide.showPairing';
  statusItem.text = '$(sync~spin) PocketIDE';
  statusItem.tooltip = 'PocketIDE Bridge Companion';
  statusItem.show();

  context.subscriptions.push(
    statusItem,
    vscode.commands.registerCommand('pocketide.showPairing', async () => {
      try {
        const res = await fetch(`${BRIDGE_HTTP}/pairing`);
        const offer = (await res.json()) as { short_code: string; lan_addr: string; machine_name: string };
        void vscode.window.showInformationMessage(
          `PocketIDE (${offer.machine_name}) · Code: ${offer.short_code} · LAN: ${offer.lan_addr}`
        );
      } catch {
        void vscode.window.showWarningMessage('pocketide-bridge is not running on port 49201.');
      }
    }),
    vscode.commands.registerCommand('pocketide.sendToPhone', async () => {
      const editor = vscode.window.activeTextEditor;
      if (!editor) return;
      const rel = vscode.workspace.asRelativePath(editor.document.uri);
      const line = editor.selection.active.line + 1;
      await pushWorkspaceSnapshot();
      void vscode.window.showInformationMessage(`Sent ${rel}:${line} context to PocketIDE.`);
    }),
    vscode.languages.onDidChangeDiagnostics(() => void pushWorkspaceSnapshot()),
    vscode.window.onDidChangeActiveTextEditor(() => void pushWorkspaceSnapshot())
  );

  void pushWorkspaceSnapshot();
}

export function deactivate(): void {
  statusItem?.dispose();
}

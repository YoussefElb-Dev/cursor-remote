import { execFile, spawn, type ChildProcess } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import path from 'node:path';
import { promisify } from 'node:util';
import type {
  FileNode,
  GitDiffFile,
  GitDiffHunk,
  TerminalSessionInfo,
  WorkspaceInfo,
} from '@cursor-remote/protocol';

const execFileAsync = promisify(execFile);

const IGNORED_DIRS = new Set(['node_modules', '.git', 'dist', 'build', '.next', 'DerivedData', '.build']);

function detectLanguage(filePath: string): string {
  const ext = path.extname(filePath).toLowerCase();
  const map: Record<string, string> = {
    '.ts': 'typescript',
    '.tsx': 'typescript',
    '.js': 'javascript',
    '.swift': 'swift',
    '.py': 'python',
    '.json': 'json',
    '.yml': 'yaml',
    '.yaml': 'yaml',
    '.md': 'markdown',
    '.rs': 'rust',
    '.go': 'go',
    '.sh': 'bash',
  };
  return map[ext] ?? 'plaintext';
}

export function parseUnifiedDiff(rawDiff: string): GitDiffFile[] {
  const files: GitDiffFile[] = [];
  const fileSections = rawDiff.split(/^diff --git /m).filter((s) => s.trim().length > 0);

  for (const section of fileSections) {
    const lines = section.split(/\r?\n/);
    const headerMatch = /^a\/(.+?) b\/(.+)$/.exec(lines[0] ?? '');
    const filePath = headerMatch ? headerMatch[2] : 'unknown';
    let status: GitDiffFile['status'] = 'modified';
    if (section.includes('new file mode')) status = 'added';
    else if (section.includes('deleted file mode')) status = 'deleted';
    else if (section.includes('rename from')) status = 'renamed';

    const hunks: GitDiffHunk[] = [];
    let currentHunk: GitDiffHunk | null = null;
    let oldLine = 0;
    let newLine = 0;
    let additions = 0;
    let deletions = 0;

    for (const line of lines.slice(1)) {
      const hunkMatch = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@(.*)$/.exec(line);
      if (hunkMatch) {
        oldLine = Number(hunkMatch[1]);
        newLine = Number(hunkMatch[2]);
        currentHunk = {
          id: crypto.randomUUID(),
          header: line,
          oldStart: oldLine,
          newStart: newLine,
          lines: [],
        };
        hunks.push(currentHunk);
        continue;
      }
      if (!currentHunk) continue;
      if (line.startsWith('+') && !line.startsWith('+++')) {
        additions++;
        currentHunk.lines.push({ type: 'add', content: line.slice(1), newLine: newLine++ });
      } else if (line.startsWith('-') && !line.startsWith('---')) {
        deletions++;
        currentHunk.lines.push({ type: 'delete', content: line.slice(1), oldLine: oldLine++ });
      } else if (line.startsWith(' ')) {
        currentHunk.lines.push({ type: 'context', content: line.slice(1), oldLine: oldLine++, newLine: newLine++ });
      }
    }

    files.push({ path: filePath, status, additions, deletions, hunks });
  }
  return files;
}

export class WorkspaceService {
  private workspaces = new Map<string, WorkspaceInfo>();
  private terminals = new Map<string, { info: TerminalSessionInfo; proc?: ChildProcess }>();

  public registerWorkspace(rootPath: string, isActive = true): WorkspaceInfo {
    const resolved = path.resolve(rootPath);
    const existing = Array.from(this.workspaces.values()).find((w) => w.path === resolved);
    if (existing) return existing;

    const info: WorkspaceInfo = {
      id: crypto.createHash('sha1').update(resolved).digest('hex').slice(0, 12),
      name: path.basename(resolved),
      path: resolved,
      gitDirtyCount: 0,
      isActive,
      openTabs: [],
      runningTerminals: 0,
      activeTasksCount: 0,
    };
    this.workspaces.set(info.id, info);
    return info;
  }

  public async listWorkspaces(): Promise<WorkspaceInfo[]> {
    const results: WorkspaceInfo[] = [];
    for (const ws of this.workspaces.values()) {
      try {
        const [{ stdout: branch }, { stdout: status }] = await Promise.all([
          execFileAsync('git', ['rev-parse', '--abbrev-ref', 'HEAD'], { cwd: ws.path }),
          execFileAsync('git', ['status', '--porcelain'], { cwd: ws.path }),
        ]);
        ws.gitBranch = branch.trim();
        ws.gitDirtyCount = status.split(/\r?\n/).filter(Boolean).length;
      } catch {
        // Non-git folder.
      }
      results.push({ ...ws });
    }
    return results;
  }

  public getWorkspacePath(workspaceId: string): string {
    const ws = this.workspaces.get(workspaceId);
    if (!ws) throw new Error(`Unknown workspace: ${workspaceId}`);
    return ws.path;
  }

  private resolveSafePath(workspaceId: string, relativePath: string): string {
    const root = this.getWorkspacePath(workspaceId);
    const resolved = path.resolve(root, relativePath);
    if (!resolved.startsWith(root)) {
      throw new Error('Path traversal outside workspace root is denied');
    }
    return resolved;
  }

  public async listFiles(workspaceId: string, relativePath = '', depth = 3): Promise<FileNode[]> {
    const root = this.resolveSafePath(workspaceId, relativePath);
    const wsRoot = this.getWorkspacePath(workspaceId);

    const walk = async (dir: string, currentDepth: number): Promise<FileNode[]> => {
      const entries = await fs.readdir(dir, { withFileTypes: true });
      const nodes: FileNode[] = [];
      for (const entry of entries) {
        if (IGNORED_DIRS.has(entry.name)) continue;
        const full = path.join(dir, entry.name);
        const rel = path.relative(wsRoot, full).replace(/\\/g, '/');
        if (entry.isDirectory()) {
          nodes.push({
            name: entry.name,
            path: rel,
            isDirectory: true,
            children: currentDepth > 0 ? await walk(full, currentDepth - 1) : [],
          });
        } else {
          const stat = await fs.stat(full).catch(() => null);
          nodes.push({
            name: entry.name,
            path: rel,
            isDirectory: false,
            sizeBytes: stat?.size,
          });
        }
      }
      return nodes.sort((a, b) => (a.isDirectory === b.isDirectory ? a.name.localeCompare(b.name) : a.isDirectory ? -1 : 1));
    };

    return walk(root, depth);
  }

  public async readFile(workspaceId: string, relativePath: string): Promise<{ content: string; language: string }> {
    const full = this.resolveSafePath(workspaceId, relativePath);
    const content = await fs.readFile(full, 'utf8');
    return { content, language: detectLanguage(full) };
  }

  public async saveUploadedFile(workspaceId: string, targetFileName: string, dataBase64: string): Promise<string> {
    const safeName = path.basename(targetFileName).replace(/[^a-zA-Z0-9._-]/g, '_');
    const relTarget = path.join('.cursor-remote', 'uploads', `${Date.now()}-${safeName}`);
    const full = this.resolveSafePath(workspaceId, relTarget);
    await fs.mkdir(path.dirname(full), { recursive: true });
    await fs.writeFile(full, Buffer.from(dataBase64, 'base64'));
    return relTarget.replace(/\\/g, '/');
  }

  public async getGitDiff(workspaceId: string): Promise<{ branch: string; files: GitDiffFile[] }> {
    const cwd = this.getWorkspacePath(workspaceId);
    const [{ stdout: branch }, { stdout: diff }] = await Promise.all([
      execFileAsync('git', ['rev-parse', '--abbrev-ref', 'HEAD'], { cwd }).catch(() => ({ stdout: 'main' })),
      execFileAsync('git', ['diff', '--unified=3'], { cwd, maxBuffer: 10 * 1024 * 1024 }).catch(() => ({ stdout: '' })),
    ]);
    return { branch: branch.trim(), files: parseUnifiedDiff(diff) };
  }

  public async runGitAction(
    workspaceId: string,
    action: 'stageAll' | 'commit' | 'push' | 'pull' | 'stash' | 'revertFile',
    opts: { filePath?: string; message?: string }
  ): Promise<string> {
    const cwd = this.getWorkspacePath(workspaceId);
    switch (action) {
      case 'stageAll':
        return (await execFileAsync('git', ['add', '-A'], { cwd })).stdout;
      case 'commit':
        return (await execFileAsync('git', ['commit', '-m', opts.message ?? 'Remote commit from Cursor Remote'], { cwd })).stdout;
      case 'push':
        return (await execFileAsync('git', ['push'], { cwd })).stdout;
      case 'pull':
        return (await execFileAsync('git', ['pull'], { cwd })).stdout;
      case 'stash':
        return (await execFileAsync('git', ['stash'], { cwd })).stdout;
      case 'revertFile':
        if (!opts.filePath) throw new Error('filePath is required for revertFile');
        return (await execFileAsync('git', ['checkout', '--', opts.filePath], { cwd })).stdout;
    }
  }

  public listTerminals(): TerminalSessionInfo[] {
    return Array.from(this.terminals.values()).map((t) => ({ ...t.info }));
  }

  public runTerminalCommand(
    workspaceId: string,
    command: string,
    onChunk: (terminalId: string, chunk: string) => void
  ): TerminalSessionInfo {
    const cwd = this.getWorkspacePath(workspaceId);
    const id = crypto.randomUUID().slice(0, 8);
    const shell = process.platform === 'win32' ? 'powershell.exe' : '/bin/bash';
    const shellArgs = process.platform === 'win32' ? ['-NoLogo', '-Command', command] : ['-lc', command];
    const proc = spawn(shell, shellArgs, { cwd, env: process.env });

    const info: TerminalSessionInfo = {
      id,
      name: command.slice(0, 32),
      cwd,
      isRunning: true,
      recentOutput: `$ ${command}\n`,
    };

    const pushChunk = (data: Buffer) => {
      const text = data.toString('utf8');
      info.recentOutput = (info.recentOutput + text).slice(-16_000);
      onChunk(id, text);
    };

    proc.stdout.on('data', pushChunk);
    proc.stderr.on('data', pushChunk);
    proc.on('close', (code) => {
      info.isRunning = false;
      info.lastExitCode = code ?? 0;
      onChunk(id, `\n[process exited with code ${info.lastExitCode}]\n`);
    });

    this.terminals.set(id, { info, proc });
    return info;
  }

  public sendTerminalInput(terminalId: string, data: string): void {
    const term = this.terminals.get(terminalId);
    if (!term?.proc) return;
    if (data === '\u0003') {
      term.proc.kill('SIGINT');
      return;
    }
    term.proc.stdin?.write(data);
  }
}

import crypto from 'node:crypto';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import type {
  AutoApproveRule,
  PermissionDecision,
  PermissionRequest,
  PermissionRiskLevel,
} from '@cursor-remote/protocol';

const DESTRUCTIVE_PATTERNS = [
  /\brm\s+(-rf|-fr|--force)/i,
  /\bgit\s+push\s+.*(--force|-f)\b/i,
  /\bgit\s+reset\s+--hard\b/i,
  /\bdrop\s+(table|database)\b/i,
  /\bdel\s+\/[fsq]/i,
  /\bRemove-Item\b.*-Recurse/i,
  /\bformat\s+[a-z]:/i,
];

const PROTECTED_FILE_PATTERNS = [/\.env(\.|$)/i, /secrets?/i, /credentials?/i, /billing/i, /\.github\/workflows/i];

export function classifyRisk(toolName: string, commandOrDiff?: string, filePaths?: string[]): {
  riskLevel: PermissionRiskLevel;
  requiresBiometric: boolean;
} {
  const lowerTool = toolName.toLowerCase();
  const text = commandOrDiff ?? '';

  if (DESTRUCTIVE_PATTERNS.some((re) => re.test(text))) {
    return { riskLevel: 'destructiveShell', requiresBiometric: true };
  }

  if (filePaths?.some((fp) => PROTECTED_FILE_PATTERNS.some((re) => re.test(fp)))) {
    return { riskLevel: 'fileEdit', requiresBiometric: true };
  }

  if (/shell|terminal|exec|bash|powershell/i.test(lowerTool)) {
    const looksReadOnly = /^(git status|git diff|git log|ls|dir|pwd|cat|rg|npm test|pytest)\b/i.test(text.trim());
    return {
      riskLevel: looksReadOnly ? 'readOnly' : 'destructiveShell',
      requiresBiometric: false,
    };
  }

  if (/fetch|http|web|curl|mcp/i.test(lowerTool)) {
    return { riskLevel: 'network', requiresBiometric: false };
  }

  if (/write|edit|delete|replace|patch/i.test(lowerTool)) {
    return { riskLevel: 'fileEdit', requiresBiometric: false };
  }

  return { riskLevel: 'readOnly', requiresBiometric: false };
}

interface PendingApproval {
  request: PermissionRequest;
  resolve: (result: { decision: PermissionDecision; reason?: string }) => void;
}

export class PermissionManager {
  private pending = new Map<string, PendingApproval>();
  private sessionApprovedTools = new Set<string>();
  private rules: AutoApproveRule[] = [
    {
      id: 'rule-readonly',
      name: 'Auto-approve read-only inspection',
      toolPattern: '^(Read|Glob|Grep|ListDir)$',
      riskLevels: ['readOnly'],
      enabled: true,
    },
  ];
  private auditPath = path.join(os.homedir(), '.cursor-remote', 'audit.jsonl');

  public getRules(): AutoApproveRule[] {
    return [...this.rules];
  }

  public setRules(rules: AutoApproveRule[]): void {
    this.rules = rules;
  }

  public getPendingRequests(): PermissionRequest[] {
    return Array.from(this.pending.values()).map((p) => p.request);
  }

  public shouldAutoApprove(req: PermissionRequest): boolean {
    if (req.requiresBiometric) return false;
    if (this.sessionApprovedTools.has(`${req.sessionId}:${req.toolName}`)) return true;

    return this.rules.some((rule) => {
      if (!rule.enabled) return false;
      if (!rule.riskLevels.includes(req.riskLevel)) return false;
      const toolRe = new RegExp(rule.toolPattern, 'i');
      if (!toolRe.test(req.toolName)) return false;
      if (rule.commandPattern && req.commandOrDiff) {
        return new RegExp(rule.commandPattern, 'i').test(req.commandOrDiff);
      }
      return true;
    });
  }

  public async requestApproval(
    params: Omit<PermissionRequest, 'id' | 'riskLevel' | 'requiresBiometric' | 'createdAt'>,
    onEmit: (request: PermissionRequest) => void
  ): Promise<{ decision: PermissionDecision; reason?: string }> {
    const { riskLevel, requiresBiometric } = classifyRisk(params.toolName, params.commandOrDiff, params.filePaths);
    const request: PermissionRequest = {
      ...params,
      id: crypto.randomUUID(),
      riskLevel,
      requiresBiometric,
      createdAt: new Date().toISOString(),
    };

    if (this.shouldAutoApprove(request)) {
      await this.appendAudit({ event: 'auto-approved', request });
      return { decision: 'approve' };
    }

    onEmit(request);
    return new Promise((resolve) => {
      this.pending.set(request.id, { request, resolve });
    });
  }

  public async resolveApproval(
    requestId: string,
    decision: PermissionDecision,
    reason?: string,
    biometricVerified = false
  ): Promise<PermissionRequest | null> {
    const entry = this.pending.get(requestId);
    if (!entry) return null;

    if (entry.request.requiresBiometric && decision !== 'deny' && !biometricVerified) {
      throw new Error('Biometric verification required for high-risk approval');
    }

    this.pending.delete(requestId);
    if (decision === 'approveSession') {
      this.sessionApprovedTools.add(`${entry.request.sessionId}:${entry.request.toolName}`);
    }
    await this.appendAudit({ event: 'resolved', requestId, decision, reason, biometricVerified });
    entry.resolve({ decision, reason });
    return entry.request;
  }

  private async appendAudit(entry: Record<string, unknown>): Promise<void> {
    try {
      await fs.mkdir(path.dirname(this.auditPath), { recursive: true });
      await fs.appendFile(this.auditPath, `${JSON.stringify({ ts: new Date().toISOString(), ...entry })}\n`, 'utf8');
    } catch {
      // Never break approval flow if disk audit fails.
    }
  }
}

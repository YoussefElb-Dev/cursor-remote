package policy

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

var (
	ErrPathTraversal       = errors.New("path escapes workspace boundary")
	ErrDestructiveAlways   = errors.New("destructive actions can never be approved with always scope")
	ErrDeniedByPolicy      = errors.New("action denied by bridge policy")
	ErrSecretBlocked       = errors.New("outbound message blocked because it contains unredacted secrets")
)

type RuleSet struct {
	AllowCommands      []string `json:"allow_commands"`
	DenyCommands       []string `json:"deny_commands"`
	NetworkAllowlist   []string `json:"network_allowlist"`
	BlockSecrets       bool     `json:"block_secrets"`
	ApprovalTimeoutSec int      `json:"approval_timeout_sec"`
	MandatoryTeamDeny  []string `json:"mandatory_team_deny"`
}

type Engine struct {
	mu             sync.RWMutex
	rules          RuleSet
	sessionAllows  map[string]map[string]bool // sid -> pattern -> allowed
	folderAllows   map[string]map[string]bool // folder -> pattern -> allowed
	alwaysAllows   map[string]bool            // non-destructive only
	audit          *AuditLog
}

func NewEngine(rules RuleSet, audit *AuditLog) *Engine {
	if rules.ApprovalTimeoutSec <= 0 {
		rules.ApprovalTimeoutSec = 180
	}
	return &Engine{
		rules:         rules,
		sessionAllows: map[string]map[string]bool{},
		folderAllows:  map[string]map[string]bool{},
		alwaysAllows:  map[string]bool{},
		audit:         audit,
	}
}

var destructivePatterns = []*regexp.Regexp{
	regexp.MustCompile(`(?i)\brm\s+-[a-z]*r[a-z]*f`),
	regexp.MustCompile(`(?i)\brm\s+-rf\b`),
	regexp.MustCompile(`(?i)\bgit\s+push\b.*(--force|-f\b|--force-with-lease)`),
	regexp.MustCompile(`(?i)\bgit\s+reset\s+--hard\b`),
	regexp.MustCompile(`(?i)\bgit\s+clean\s+-[a-z]*f`),
	regexp.MustCompile(`(?i)\b(drop\s+table|drop\s+database|truncate\s+table)\b`),
	regexp.MustCompile(`(?i)\b(mkfs|dd\s+if=|format\s+[a-z]:|shutdown|reboot|del\s+/f\s+/s|remove-item\s+.*-recurse\s+.*-force)\b`),
	regexp.MustCompile(`(?i)chmod\s+-R\s+777`),
}

var networkPatterns = []*regexp.Regexp{
	regexp.MustCompile(`(?i)\b(curl|wget|ssh|scp|rsync|nc|netcat|invoke-webrequest|invoke-restmethod|git\s+push|git\s+fetch|git\s+pull|npm\s+publish|docker\s+push)\b`),
}

var readOnlyPatterns = []*regexp.Regexp{
	regexp.MustCompile(`(?i)^(ls|dir|pwd|cat|head|tail|git\s+status|git\s+log|git\s+diff|git\s+branch|go\s+version|node\s+-v|rg|grep|find|which|where)(\s|$)`),
}

// ClassifyRisk assigns a risk level and a one-line plain explanation (F023, F127).
func ClassifyRisk(toolName, command string) (pb.RiskLevel, string) {
	lowerTool := strings.ToLower(strings.TrimSpace(toolName))
	trimmedCmd := strings.TrimSpace(command)

	if lowerTool == "read_file" || lowerTool == "search" || lowerTool == "grep" || lowerTool == "list_dir" {
		return pb.RiskLevel_RISK_LEVEL_READ_ONLY, "Reads files inside the workspace without modifying state."
	}
	for _, re := range destructivePatterns {
		if re.MatchString(trimmedCmd) {
			return pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE, "Potentially irreversible deletion, force-push, or system modification."
		}
	}
	for _, re := range networkPatterns {
		if re.MatchString(trimmedCmd) {
			return pb.RiskLevel_RISK_LEVEL_NETWORK, "Performs outbound network or remote repository access."
		}
	}
	if lowerTool == "shell" || lowerTool == "bash" {
		for _, re := range readOnlyPatterns {
			if re.MatchString(trimmedCmd) {
				return pb.RiskLevel_RISK_LEVEL_READ_ONLY, "Read-only diagnostic shell command."
			}
		}
		return pb.RiskLevel_RISK_LEVEL_WRITE, "Executes a shell command that can modify workspace files."
	}
	if lowerTool == "edit_file" || lowerTool == "write_file" {
		return pb.RiskLevel_RISK_LEVEL_WRITE, "Modifies files inside the workspace."
	}
	return pb.RiskLevel_RISK_LEVEL_WRITE, "Invokes an agent tool with write capability."
}

// AllowedScopesForRisk computes the allowed approval scopes. Destructive actions NEVER include ALWAYS.
func AllowedScopesForRisk(risk pb.RiskLevel) []pb.ApprovalScope {
	if risk == pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE {
		return []pb.ApprovalScope{pb.ApprovalScope_APPROVAL_SCOPE_ONCE}
	}
	return []pb.ApprovalScope{
		pb.ApprovalScope_APPROVAL_SCOPE_ONCE,
		pb.ApprovalScope_APPROVAL_SCOPE_SESSION,
		pb.ApprovalScope_APPROVAL_SCOPE_FOLDER,
		pb.ApprovalScope_APPROVAL_SCOPE_ALWAYS,
	}
}

// ValidateApprovalDecision enforces bridge-side hard limits: phone can never loosen deny lists
// and can never grant ALWAYS scope to destructive actions (Acceptance Criterion #9).
func (e *Engine) ValidateApprovalDecision(sid, workspacePath, toolName, command string, decision pb.PermissionDecision, scope pb.ApprovalScope) error {
	risk, _ := ClassifyRisk(toolName, command)
	if decision == pb.PermissionDecision_PERMISSION_DECISION_APPROVE {
		if e.isHardDenied(command) {
			return ErrDeniedByPolicy
		}
		if risk == pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE && scope == pb.ApprovalScope_APPROVAL_SCOPE_ALWAYS {
			return ErrDestructiveAlways
		}
		// Record scoped grant for future evaluations.
		key := permissionKey(toolName, command)
		e.mu.Lock()
		switch scope {
		case pb.ApprovalScope_APPROVAL_SCOPE_SESSION:
			if e.sessionAllows[sid] == nil {
				e.sessionAllows[sid] = map[string]bool{}
			}
			e.sessionAllows[sid][key] = true
		case pb.ApprovalScope_APPROVAL_SCOPE_FOLDER:
			if e.folderAllows[workspacePath] == nil {
				e.folderAllows[workspacePath] = map[string]bool{}
			}
			e.folderAllows[workspacePath][key] = true
		case pb.ApprovalScope_APPROVAL_SCOPE_ALWAYS:
			e.alwaysAllows[key] = true
		}
		e.mu.Unlock()
	}

	if e.audit != nil {
		_ = e.audit.Record(AuditEntry{
			TimestampMs: time.Now().UnixMilli(),
			Kind:        "permission.decision",
			SessionID:   sid,
			Tool:        toolName,
			Summary:     fmt.Sprintf("%s (%s): %s", decision.String(), scope.String(), RedactSecrets(command)),
			Risk:        risk.String(),
		})
	}
	return nil
}

// EvaluatePreApproval checks whether a tool call is automatically denied or pre-approved by policy.
func (e *Engine) EvaluatePreApproval(sid, workspacePath, toolName, command string) (decision string, reason string) {
	if e.isHardDenied(command) {
		return "deny", "Blocked by bridge deny policy"
	}
	risk, _ := ClassifyRisk(toolName, command)
	if risk == pb.RiskLevel_RISK_LEVEL_DESTRUCTIVE {
		return "ask", "Destructive actions always require explicit confirmation"
	}
	key := permissionKey(toolName, command)
	e.mu.RLock()
	defer e.mu.RUnlock()
	if e.alwaysAllows[key] || e.sessionAllows[sid][key] || e.folderAllows[workspacePath][key] {
		return "allow", "Matched active approval scope"
	}
	for _, pat := range e.rules.AllowCommands {
		if pat != "" && strings.HasPrefix(strings.TrimSpace(command), pat) {
			return "allow", "Matched config allow_commands"
		}
	}
	return "ask", "Requires user approval"
}

func (e *Engine) isHardDenied(command string) bool {
	e.mu.RLock()
	defer e.mu.RUnlock()
	lower := strings.ToLower(command)
	for _, pat := range append(e.rules.DenyCommands, e.rules.MandatoryTeamDeny...) {
		p := strings.ToLower(strings.TrimSpace(pat))
		if p != "" && strings.Contains(lower, p) {
			return true
		}
	}
	return false
}

func (e *Engine) Rules() RuleSet {
	e.mu.RLock()
	defer e.mu.RUnlock()
	return e.rules
}

func permissionKey(toolName, command string) string {
	parts := strings.Fields(command)
	prefix := ""
	if len(parts) > 0 {
		prefix = parts[0]
		if len(parts) > 1 && (prefix == "git" || prefix == "go" || prefix == "npm" || prefix == "cargo") {
			prefix = prefix + " " + parts[1]
		}
	}
	return strings.ToLower(toolName) + ":" + strings.ToLower(prefix)
}

// ResolveSafePath strictly jails a relative path inside workspaceRoot, defeating ..
// traversal, drive-letter / absolute escapes, null bytes, and symlink escapes.
func ResolveSafePath(workspaceRoot, requested string) (string, error) {
	if strings.ContainsRune(requested, 0) {
		return "", ErrPathTraversal
	}
	cleanedReq := filepath.Clean(requested)
	if filepath.IsAbs(cleanedReq) {
		return "", ErrPathTraversal
	}
	rootAbs, err := filepath.Abs(workspaceRoot)
	if err != nil {
		return "", err
	}
	if evalRoot, err := filepath.EvalSymlinks(rootAbs); err == nil {
		rootAbs = evalRoot
	}

	candidate := filepath.Join(rootAbs, cleanedReq)
	candidateAbs, err := filepath.Abs(candidate)
	if err != nil {
		return "", err
	}
	if evalCand, err := filepath.EvalSymlinks(candidateAbs); err == nil {
		candidateAbs = evalCand
	}

	rel, err := filepath.Rel(rootAbs, candidateAbs)
	if err != nil {
		return "", ErrPathTraversal
	}
	if rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) || filepath.IsAbs(rel) {
		return "", ErrPathTraversal
	}
	return candidateAbs, nil
}

var secretRegexes = []*regexp.Regexp{
	regexp.MustCompile(`\bsk-[A-Za-z0-9_\-]{20,}\b`),
	regexp.MustCompile(`\bgh[pousr]_[A-Za-z0-9]{20,}\b`),
	regexp.MustCompile(`\bcursor_[A-Za-z0-9_\-]{16,}\b`),
	regexp.MustCompile(`\bAIza[0-9A-Za-z\-_]{30,}\b`),
	regexp.MustCompile(`\bAKIA[0-9A-Z]{16}\b`),
	regexp.MustCompile(`(?i)(authorization\s*[:=]\s*bearer\s+)[A-Za-z0-9._\-]{12,}`),
	regexp.MustCompile(`(?im)^([A-Z0-9_]*(?:API_KEY|SECRET|TOKEN|PASSWORD)[A-Z0-9_]*\s*=\s*)([^\s#"']+|"[^"]+"|'[^']+')`),
}

// ContainsSecret reports whether text contains a recognized API key, token, or .env secret (F122).
func ContainsSecret(text string) bool {
	for _, re := range secretRegexes {
		if re.MatchString(text) {
			return true
		}
	}
	return false
}

// RedactSecrets masks API keys, bearer tokens, and .env secret assignments.
func RedactSecrets(text string) string {
	out := text
	for i, re := range secretRegexes {
		if i >= 5 {
			out = re.ReplaceAllString(out, "${1}[REDACTED]")
		} else {
			out = re.ReplaceAllString(out, "[REDACTED_SECRET]")
		}
	}
	return out
}

type AuditEntry struct {
	TimestampMs int64  `json:"timestamp_ms"`
	Kind        string `json:"kind"`
	SessionID   string `json:"session_id,omitempty"`
	DeviceID    string `json:"device_id,omitempty"`
	Tool        string `json:"tool,omitempty"`
	Risk        string `json:"risk,omitempty"`
	Summary     string `json:"summary"`
}

// AuditLog writes append-only JSONL records of every command, approval, and file change (F123).
type AuditLog struct {
	mu      sync.Mutex
	path    string
	entries []AuditEntry
}

func NewAuditLog(path string) (*AuditLog, error) {
	if path != "" {
		if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
			return nil, err
		}
	}
	return &AuditLog{path: path}, nil
}

func (a *AuditLog) Record(entry AuditEntry) error {
	a.mu.Lock()
	defer a.mu.Unlock()
	if entry.TimestampMs == 0 {
		entry.TimestampMs = time.Now().UnixMilli()
	}
	a.entries = append(a.entries, entry)
	if len(a.entries) > 2000 {
		a.entries = a.entries[len(a.entries)-2000:]
	}
	if a.path == "" {
		return nil
	}
	f, err := os.OpenFile(a.path, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer f.Close()
	b, err := json.Marshal(entry)
	if err != nil {
		return err
	}
	_, err = f.Write(append(b, '\n'))
	return err
}

func (a *AuditLog) Recent(limit int) []AuditEntry {
	a.mu.Lock()
	defer a.mu.Unlock()
	if limit <= 0 || limit > len(a.entries) {
		limit = len(a.entries)
	}
	out := make([]AuditEntry, limit)
	copy(out, a.entries[len(a.entries)-limit:])
	return out
}

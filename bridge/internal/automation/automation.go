package automation

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// ScheduledJob represents a recurring automated session prompt (F147).
type ScheduledJob struct {
	ID             string    `json:"id"`
	Name           string    `json:"name"`
	WorkspacePath  string    `json:"workspace_path"`
	Prompt         string    `json:"prompt"`
	Model          string    `json:"model,omitempty"`
	IntervalMinute int       `json:"interval_minute"`
	Enabled        bool      `json:"enabled"`
	LastRunAt      time.Time `json:"last_run_at,omitempty"`
	NextRunAt      time.Time `json:"next_run_at,omitempty"`
}

// WorkflowStep is one stage in a saved multi-step workflow (F150).
type WorkflowStep struct {
	ID              string `json:"id"`
	Title           string `json:"title"`
	Prompt          string `json:"prompt"`
	RequireApproval bool   `json:"require_approval"`
}

// Workflow is a reusable sequence of prompts with optional approval gates.
type Workflow struct {
	ID          string         `json:"id"`
	Name        string         `json:"name"`
	Description string         `json:"description,omitempty"`
	Steps       []WorkflowStep `json:"steps"`
	UpdatedAt   time.Time      `json:"updated_at"`
}

// WebhookConfig stores incoming/outgoing webhook secrets and targets (F148, F157).
type WebhookConfig struct {
	IncomingSecret string   `json:"incoming_secret,omitempty"`
	OutgoingURLs   []string `json:"outgoing_urls,omitempty"`
	OutgoingSecret string   `json:"outgoing_secret,omitempty"`
}

// ConfigFileInfo represents a discovered Cursor rules, hooks, or MCP config file (F036, F037, F154, F155).
type ConfigFileInfo struct {
	Kind     string `json:"kind"` // rules | mcp | hooks | instructions
	Path     string `json:"path"`
	RelPath  string `json:"rel_path"`
	Size     int64  `json:"size"`
	Editable bool   `json:"editable"`
}

// MCPServerSummary summarizes a configured MCP server from mcp.json.
type MCPServerSummary struct {
	Name      string   `json:"name"`
	Command   string   `json:"command,omitempty"`
	Args      []string `json:"args,omitempty"`
	URL       string   `json:"url,omitempty"`
	Transport string   `json:"transport"`
	Source    string   `json:"source"`
}

// WorkspaceConfigReport bundles rules, hooks, instructions, and MCP servers.
type WorkspaceConfigReport struct {
	Files      []ConfigFileInfo   `json:"files"`
	MCPServers []MCPServerSummary `json:"mcp_servers"`
}

// DoctorCheck describes one diagnostic check (F164).
type DoctorCheck struct {
	Name    string `json:"name"`
	Status  string `json:"status"` // ok | warn | fail
	Detail  string `json:"detail"`
	FixHint string `json:"fix_hint,omitempty"`
}

// DoctorReport is returned by RunDoctor.
type DoctorReport struct {
	CheckedAt time.Time     `json:"checked_at"`
	HostOS    string        `json:"host_os"`
	Checks    []DoctorCheck `json:"checks"`
	Healthy   bool          `json:"healthy"`
}

// Engine manages scheduled jobs, saved workflows, and webhooks.
type Engine struct {
	mu         sync.RWMutex
	dataDir    string
	jobs       map[string]ScheduledJob
	workflows  map[string]Workflow
	webhooks   WebhookConfig
	onTrigger  func(ctx context.Context, job ScheduledJob)
	httpClient *http.Client
}

// NewEngine creates an automation engine persisted under dataDir.
func NewEngine(dataDir string, onTrigger func(ctx context.Context, job ScheduledJob)) *Engine {
	e := &Engine{
		dataDir:   dataDir,
		jobs:      make(map[string]ScheduledJob),
		workflows: make(map[string]Workflow),
		onTrigger: onTrigger,
		httpClient: &http.Client{
			Timeout: 10 * time.Second,
		},
	}
	_ = e.load()
	return e
}

func (e *Engine) statePath() string {
	return filepath.Join(e.dataDir, "automation.json")
}

type persistedAutomation struct {
	Jobs      []ScheduledJob `json:"jobs"`
	Workflows []Workflow     `json:"workflows"`
	Webhooks  WebhookConfig  `json:"webhooks"`
}

func (e *Engine) load() error {
	if e.dataDir == "" {
		return nil
	}
	raw, err := os.ReadFile(e.statePath())
	if err != nil {
		return err
	}
	var state persistedAutomation
	if err := json.Unmarshal(raw, &state); err != nil {
		return err
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	for _, j := range state.Jobs {
		e.jobs[j.ID] = j
	}
	for _, w := range state.Workflows {
		e.workflows[w.ID] = w
	}
	e.webhooks = state.Webhooks
	return nil
}

func (e *Engine) saveLocked() error {
	if e.dataDir == "" {
		return nil
	}
	if err := os.MkdirAll(e.dataDir, 0o700); err != nil {
		return err
	}
	state := persistedAutomation{
		Jobs:      make([]ScheduledJob, 0, len(e.jobs)),
		Workflows: make([]Workflow, 0, len(e.workflows)),
		Webhooks:  e.webhooks,
	}
	for _, j := range e.jobs {
		state.Jobs = append(state.Jobs, j)
	}
	for _, w := range e.workflows {
		state.Workflows = append(state.Workflows, w)
	}
	raw, err := json.MarshalIndent(state, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(e.statePath(), raw, 0o600)
}

// UpsertJob adds or updates a scheduled job.
func (e *Engine) UpsertJob(job ScheduledJob) (ScheduledJob, error) {
	if strings.TrimSpace(job.ID) == "" {
		return ScheduledJob{}, errors.New("job id is required")
	}
	if job.IntervalMinute < 1 {
		job.IntervalMinute = 60
	}
	if job.NextRunAt.IsZero() && job.Enabled {
		job.NextRunAt = time.Now().UTC().Add(time.Duration(job.IntervalMinute) * time.Minute)
	}
	e.mu.Lock()
	defer e.mu.Unlock()
	e.jobs[job.ID] = job
	return job, e.saveLocked()
}

// DeleteJob removes a scheduled job.
func (e *Engine) DeleteJob(id string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	delete(e.jobs, id)
	return e.saveLocked()
}

// ListJobs returns all scheduled jobs.
func (e *Engine) ListJobs() []ScheduledJob {
	e.mu.RLock()
	defer e.mu.RUnlock()
	out := make([]ScheduledJob, 0, len(e.jobs))
	for _, j := range e.jobs {
		out = append(out, j)
	}
	return out
}

// UpsertWorkflow stores a workflow template.
func (e *Engine) UpsertWorkflow(wf Workflow) (Workflow, error) {
	if strings.TrimSpace(wf.ID) == "" {
		return Workflow{}, errors.New("workflow id is required")
	}
	wf.UpdatedAt = time.Now().UTC()
	e.mu.Lock()
	defer e.mu.Unlock()
	e.workflows[wf.ID] = wf
	return wf, e.saveLocked()
}

// ListWorkflows returns all saved workflows.
func (e *Engine) ListWorkflows() []Workflow {
	e.mu.RLock()
	defer e.mu.RUnlock()
	out := make([]Workflow, 0, len(e.workflows))
	for _, w := range e.workflows {
		out = append(out, w)
	}
	return out
}

// SetWebhooks updates incoming/outgoing webhook settings.
func (e *Engine) SetWebhooks(cfg WebhookConfig) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.webhooks = cfg
	return e.saveLocked()
}

// WebhookSettings returns current webhook configuration.
func (e *Engine) WebhookSettings() WebhookConfig {
	e.mu.RLock()
	defer e.mu.RUnlock()
	return e.webhooks
}

// StartScheduler runs due scheduled jobs until ctx is canceled.
func (e *Engine) StartScheduler(ctx context.Context) {
	ticker := time.NewTicker(15 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case now := <-ticker.C:
			nowUTC := now.UTC()
			var due []ScheduledJob
			e.mu.Lock()
			for id, job := range e.jobs {
				if !job.Enabled || job.NextRunAt.IsZero() || nowUTC.Before(job.NextRunAt) {
					continue
				}
				job.LastRunAt = nowUTC
				job.NextRunAt = nowUTC.Add(time.Duration(job.IntervalMinute) * time.Minute)
				e.jobs[id] = job
				due = append(due, job)
			}
			if len(due) > 0 {
				_ = e.saveLocked()
			}
			e.mu.Unlock()
			for _, job := range due {
				if e.onTrigger != nil {
					go e.onTrigger(ctx, job)
				}
			}
		}
	}
}

// VerifyWebhookSignature validates an HMAC-SHA256 hex digest (optionally prefixed with "sha256=").
func VerifyWebhookSignature(secret string, body []byte, signatureHeader string) bool {
	if secret == "" || signatureHeader == "" {
		return false
	}
	sig := strings.TrimPrefix(strings.TrimSpace(signatureHeader), "sha256=")
	provided, err := hex.DecodeString(sig)
	if err != nil {
		return false
	}
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write(body)
	expected := mac.Sum(nil)
	return hmac.Equal(provided, expected)
}

// NotifyOutgoing sends a signed JSON event payload to all configured outgoing webhooks (F157).
func (e *Engine) NotifyOutgoing(ctx context.Context, eventType string, payload map[string]any) {
	e.mu.RLock()
	urls := append([]string(nil), e.webhooks.OutgoingURLs...)
	secret := e.webhooks.OutgoingSecret
	e.mu.RUnlock()
	if len(urls) == 0 {
		return
	}
	envelope := map[string]any{
		"event":     eventType,
		"timestamp": time.Now().UTC().Format(time.RFC3339),
		"payload":   payload,
	}
	body, err := json.Marshal(envelope)
	if err != nil {
		return
	}
	var sig string
	if secret != "" {
		mac := hmac.New(sha256.New, []byte(secret))
		mac.Write(body)
		sig = "sha256=" + hex.EncodeToString(mac.Sum(nil))
	}
	for _, target := range urls {
		req, err := http.NewRequestWithContext(ctx, http.MethodPost, target, bytes.NewReader(body))
		if err != nil {
			continue
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("User-Agent", "PocketIDE-Bridge/1.0")
		if sig != "" {
			req.Header.Set("X-PocketIDE-Signature", sig)
		}
		resp, err := e.httpClient.Do(req)
		if err == nil {
			_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
			_ = resp.Body.Close()
		}
	}
}

// InspectWorkspaceConfig discovers Cursor rules, hooks, AGENTS.md, and MCP servers (F036, F037, F154, F155).
func InspectWorkspaceConfig(workspaceRoot string) WorkspaceConfigReport {
	report := WorkspaceConfigReport{
		Files:      []ConfigFileInfo{},
		MCPServers: []MCPServerSummary{},
	}
	if workspaceRoot == "" {
		return report
	}
	checkSingle := func(rel, kind string) {
		full := filepath.Join(workspaceRoot, rel)
		if info, err := os.Stat(full); err == nil && !info.IsDir() {
			report.Files = append(report.Files, ConfigFileInfo{
				Kind:     kind,
				Path:     full,
				RelPath:  filepath.ToSlash(rel),
				Size:     info.Size(),
				Editable: true,
			})
		}
	}
	checkSingle(".cursorrules", "rules")
	checkSingle("AGENTS.md", "instructions")
	checkSingle("CLAUDE.md", "instructions")
	checkSingle(".cursor/hooks.json", "hooks")
	checkSingle(".cursor/mcp.json", "mcp")

	rulesDir := filepath.Join(workspaceRoot, ".cursor", "rules")
	if entries, err := os.ReadDir(rulesDir); err == nil {
		for _, entry := range entries {
			if entry.IsDir() {
				continue
			}
			info, err := entry.Info()
			if err != nil {
				continue
			}
			rel := filepath.ToSlash(filepath.Join(".cursor", "rules", entry.Name()))
			report.Files = append(report.Files, ConfigFileInfo{
				Kind:     "rules",
				Path:     filepath.Join(rulesDir, entry.Name()),
				RelPath:  rel,
				Size:     info.Size(),
				Editable: true,
			})
		}
	}

	parseMCP := func(path, source string) {
		raw, err := os.ReadFile(path)
		if err != nil {
			return
		}
		var doc struct {
			MCPServers map[string]struct {
				Command string   `json:"command"`
				Args    []string `json:"args"`
				URL     string   `json:"url"`
			} `json:"mcpServers"`
		}
		if err := json.Unmarshal(raw, &doc); err != nil {
			return
		}
		for name, srv := range doc.MCPServers {
			transport := "stdio"
			if srv.URL != "" {
				transport = "http"
			}
			report.MCPServers = append(report.MCPServers, MCPServerSummary{
				Name:      name,
				Command:   srv.Command,
				Args:      srv.Args,
				URL:       srv.URL,
				Transport: transport,
				Source:    source,
			})
		}
	}
	parseMCP(filepath.Join(workspaceRoot, ".cursor", "mcp.json"), "workspace")
	if home, err := os.UserHomeDir(); err == nil {
		parseMCP(filepath.Join(home, ".cursor", "mcp.json"), "user")
	}
	return report
}

// RunDoctor performs host diagnostics for `pocketide-bridge doctor` (F164).
func RunDoctor(ctx context.Context, dataDir, relayURL string) DoctorReport {
	report := DoctorReport{
		CheckedAt: time.Now().UTC(),
		HostOS:    os.Getenv("OS"),
		Healthy:   true,
	}
	if report.HostOS == "" {
		report.HostOS = "unix"
	}

	addCheck := func(name, status, detail, hint string) {
		if status == "fail" {
			report.Healthy = false
		}
		report.Checks = append(report.Checks, DoctorCheck{
			Name:    name,
			Status:  status,
			Detail:  detail,
			FixHint: hint,
		})
	}

	// 1. Check config/data directory
	if dataDir != "" {
		if err := os.MkdirAll(dataDir, 0o700); err != nil {
			addCheck("state_dir", "fail", err.Error(), "Ensure write permissions to ~/.pocketide")
		} else {
			addCheck("state_dir", "ok", dataDir, "")
		}
	}

	// 2. Check git
	if p, err := exec.LookPath("git"); err == nil {
		addCheck("git", "ok", p, "")
	} else {
		addCheck("git", "warn", "git not found on PATH", "Install Git to enable diffs, checkpoints, and worktrees")
	}

	// 3. Check Cursor CLI (agent) and desktop cursor
	if p, err := exec.LookPath("agent"); err == nil {
		addCheck("cursor_cli_agent", "ok", p, "")
	} else {
		addCheck("cursor_cli_agent", "warn", "Cursor CLI 'agent' binary not on PATH (custom model endpoints & Cloud Agents remain available)", "Install Cursor CLI: https://cursor.com/cli")
	}
	if p, err := exec.LookPath("cursor"); err == nil {
		addCheck("cursor_editor", "ok", p, "")
	} else {
		addCheck("cursor_editor", "warn", "cursor CLI not on PATH", "Run 'Shell Command: Install cursor command in PATH' inside Cursor")
	}

	// 4. Optional extra adapters
	if p, err := exec.LookPath("claude"); err == nil {
		addCheck("claude_code_cli", "ok", p, "")
	}
	if p, err := exec.LookPath("codex"); err == nil {
		addCheck("codex_cli", "ok", p, "")
	}

	// 5. Probe local OpenAI-compatible & Ollama model endpoints
	localEndpoints := []struct {
		name string
		addr string
	}{
		{"local_proxy_10100", "127.0.0.1:10100"},
		{"lm_studio_1234", "127.0.0.1:1234"},
		{"ollama_11434", "127.0.0.1:11434"},
	}
	for _, ep := range localEndpoints {
		conn, err := net.DialTimeout("tcp", ep.addr, 250*time.Millisecond)
		if err == nil {
			_ = conn.Close()
			addCheck(ep.name, "ok", "listening on "+ep.addr, "")
		}
	}

	// 6. Probe relay healthz if configured
	if relayURL != "" {
		healthURL := strings.TrimRight(relayURL, "/")
		healthURL = strings.Replace(healthURL, "wss://", "https://", 1)
		healthURL = strings.Replace(healthURL, "ws://", "http://", 1)
		if !strings.HasSuffix(healthURL, "/healthz") {
			healthURL += "/healthz"
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, healthURL, nil)
		if err == nil {
			client := &http.Client{Timeout: 2 * time.Second}
			resp, err := client.Do(req)
			if err != nil {
				addCheck("relay_health", "warn", fmt.Sprintf("unreachable: %v", err), "Start pocketide-relay or verify relay_url in config.toml")
			} else {
				_ = resp.Body.Close()
				if resp.StatusCode == http.StatusOK {
					addCheck("relay_health", "ok", healthURL, "")
				} else {
					addCheck("relay_health", "warn", fmt.Sprintf("status %d from %s", resp.StatusCode, healthURL), "")
				}
			}
		}
	}

	return report
}

package workspace

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/pocketide/pocketide/bridge/internal/policy"
	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
)

var (
	ErrWorkspaceNotFound = errors.New("workspace not found")
	ErrEditConflict      = errors.New("file changed on disk since last read (sha256 mismatch)")
)

type FileEntry struct {
	Path      string `json:"path"`
	IsDir     bool   `json:"is_dir"`
	SizeBytes int64  `json:"size_bytes"`
}

type FileReadResult struct {
	Path       string `json:"path"`
	Content    string `json:"content"`
	TotalLines int    `json:"total_lines"`
	SHA256     string `json:"sha256"`
}

type GitStatusResult struct {
	Branch    string   `json:"branch"`
	Ahead     int      `json:"ahead"`
	Behind    int      `json:"behind"`
	Dirty     []string `json:"dirty"`
	Conflicts []string `json:"conflicts"`
	IsClean   bool     `json:"is_clean"`
}

type Checkpoint struct {
	ID        string `json:"id"`
	SessionID string `json:"session_id"`
	TurnID    string `json:"turn_id"`
	CreatedAt int64  `json:"created_at_ms"`
	GitRef    string `json:"git_ref"`
	Summary   string `json:"summary"`
}

type terminalProcess struct {
	id     string
	cmd    *exec.Cmd
	stdin  io.WriteCloser
	cancel context.CancelFunc
}

type Manager struct {
	mu          sync.RWMutex
	workspaces  map[string]*pb.WorkspaceInfo
	terminals   map[string]*terminalProcess
	checkpoints map[string][]Checkpoint
}

func NewManager(initialPaths []string) *Manager {
	m := &Manager{
		workspaces:  map[string]*pb.WorkspaceInfo{},
		terminals:   map[string]*terminalProcess{},
		checkpoints: map[string][]Checkpoint{},
	}
	for i, p := range initialPaths {
		abs, err := filepath.Abs(p)
		if err != nil {
			continue
		}
		id := fmt.Sprintf("ws_%d", i+1)
		m.RegisterWorkspace(id, abs)
	}
	return m
}

func (m *Manager) RegisterWorkspace(id, rootPath string) *pb.WorkspaceInfo {
	abs, _ := filepath.Abs(rootPath)
	branch, dirty := probeGitQuick(abs)
	ws := &pb.WorkspaceInfo{
		Id:        id,
		Name:      filepath.Base(abs),
		Path:      abs,
		GitBranch: branch,
		IsDirty:   dirty,
	}
	m.mu.Lock()
	m.workspaces[id] = ws
	m.mu.Unlock()
	return ws
}

func (m *Manager) ListWorkspaces() []*pb.WorkspaceInfo {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make([]*pb.WorkspaceInfo, 0, len(m.workspaces))
	for _, w := range m.workspaces {
		branch, dirty := probeGitQuick(w.Path)
		out = append(out, &pb.WorkspaceInfo{
			Id:        w.Id,
			Name:      w.Name,
			Path:      w.Path,
			GitBranch: branch,
			IsDirty:   dirty,
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
}

func (m *Manager) WorkspacePath(workspaceID string) (string, error) {
	m.mu.RLock()
	ws, ok := m.workspaces[workspaceID]
	m.mu.RUnlock()
	if !ok {
		return "", ErrWorkspaceNotFound
	}
	return ws.Path, nil
}

// ReadFile enforces strict workspace path jailing via policy.ResolveSafePath (F048, Security Test).
func (m *Manager) ReadFile(workspaceID, relPath string, startLine, endLine uint32) (*FileReadResult, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return nil, err
	}
	safePath, err := policy.ResolveSafePath(root, relPath)
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(safePath)
	if err != nil {
		return nil, err
	}
	sum := sha256.Sum256(data)
	lines := strings.Split(string(data), "\n")
	total := len(lines)
	if startLine > 0 || endLine > 0 {
		s := int(startLine)
		if s < 1 {
			s = 1
		}
		e := int(endLine)
		if e <= 0 || e > total {
			e = total
		}
		if s > total {
			lines = nil
		} else {
			lines = lines[s-1 : e]
		}
	}
	return &FileReadResult{
		Path:       filepath.ToSlash(relPath),
		Content:    strings.Join(lines, "\n"),
		TotalLines: total,
		SHA256:     hex.EncodeToString(sum[:]),
	}, nil
}

// QuickEdit writes a small edit with optimistic SHA-256 conflict detection (F050).
func (m *Manager) QuickEdit(workspaceID, relPath, expectedSHA256, newContent string) (string, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return "", err
	}
	safePath, err := policy.ResolveSafePath(root, relPath)
	if err != nil {
		return "", err
	}
	if expectedSHA256 != "" {
		cur, err := os.ReadFile(safePath)
		if err == nil {
			sum := sha256.Sum256(cur)
			if hex.EncodeToString(sum[:]) != expectedSHA256 {
				return "", ErrEditConflict
			}
		}
	}
	if err := os.MkdirAll(filepath.Dir(safePath), 0o755); err != nil {
		return "", err
	}
	if err := os.WriteFile(safePath, []byte(newContent), 0o644); err != nil {
		return "", err
	}
	newSum := sha256.Sum256([]byte(newContent))
	return hex.EncodeToString(newSum[:]), nil
}

// ListFiles returns workspace entries honoring common ignored directories and optional fuzzy query (F047).
func (m *Manager) ListFiles(workspaceID, query string, maxEntries int) ([]FileEntry, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return nil, err
	}
	if maxEntries <= 0 {
		maxEntries = 500
	}
	ignored := map[string]bool{".git": true, "node_modules": true, "DerivedData": true, ".build": true, "dist": true, "target": true}
	q := strings.ToLower(strings.TrimSpace(query))
	var entries []FileEntry
	_ = filepath.WalkDir(root, func(p string, d os.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if p == root {
			return nil
		}
		if d.IsDir() && ignored[d.Name()] {
			return filepath.SkipDir
		}
		rel, err := filepath.Rel(root, p)
		if err != nil {
			return nil
		}
		slashRel := filepath.ToSlash(rel)
		if q != "" && !strings.Contains(strings.ToLower(slashRel), q) {
			return nil
		}
		var sz int64
		if info, err := d.Info(); err == nil && !d.IsDir() {
			sz = info.Size()
		}
		entries = append(entries, FileEntry{Path: slashRel, IsDir: d.IsDir(), SizeBytes: sz})
		if len(entries) >= maxEntries {
			return filepath.SkipAll
		}
		return nil
	})
	return entries, nil
}

func (m *Manager) GitStatus(ctx context.Context, workspaceID string) (*GitStatusResult, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return nil, err
	}
	out, err := runGit(ctx, root, "status", "--porcelain=v1", "-b")
	if err != nil {
		return nil, err
	}
	res := &GitStatusResult{Branch: "HEAD"}
	for _, line := range strings.Split(out, "\n") {
		line = strings.TrimRight(line, "\r")
		if line == "" {
			continue
		}
		if strings.HasPrefix(line, "## ") {
			header := strings.TrimPrefix(line, "## ")
			if idx := strings.Index(header, "..."); idx >= 0 {
				res.Branch = header[:idx]
			} else {
				res.Branch = strings.Fields(header)[0]
			}
			if strings.Contains(header, "ahead ") {
				_, _ = fmt.Sscanf(header[strings.Index(header, "ahead "):], "ahead %d", &res.Ahead)
			}
			if strings.Contains(header, "behind ") {
				_, _ = fmt.Sscanf(header[strings.Index(header, "behind "):], "behind %d", &res.Behind)
			}
			continue
		}
		if strings.HasPrefix(line, "UU") || strings.HasPrefix(line, "AA") || strings.HasPrefix(line, "DD") {
			res.Conflicts = append(res.Conflicts, strings.TrimSpace(line[3:]))
		}
		res.Dirty = append(res.Dirty, line)
	}
	res.IsClean = len(res.Dirty) == 0
	return res, nil
}

func (m *Manager) GitDiff(ctx context.Context, workspaceID string) (string, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return "", err
	}
	return runGit(ctx, root, "diff")
}

func (m *Manager) GitCommit(ctx context.Context, workspaceID, message string, paths []string, stageAll bool) (string, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return "", err
	}
	if strings.TrimSpace(message) == "" {
		return "", fmt.Errorf("commit message is required")
	}
	if stageAll {
		if _, err := runGit(ctx, root, "add", "-A"); err != nil {
			return "", err
		}
	} else if len(paths) > 0 {
		args := append([]string{"add", "--"}, paths...)
		if _, err := runGit(ctx, root, args...); err != nil {
			return "", err
		}
	}
	return runGit(ctx, root, "commit", "-m", message)
}

// CreateWorktree creates an isolated git worktree for parallel agent sessions (F033, F152).
func (m *Manager) CreateWorktree(ctx context.Context, workspaceID, branchName string) (string, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return "", err
	}
	safeBranch := strings.NewReplacer("/", "-", " ", "-").Replace(branchName)
	target := filepath.Join(filepath.Dir(root), fmt.Sprintf("%s-wt-%s", filepath.Base(root), safeBranch))
	if _, err := runGit(ctx, root, "worktree", "add", "-b", branchName, target); err != nil {
		return "", err
	}
	return target, nil
}

// CreateCheckpoint snapshots working tree state using git stash create before an agent turn (F059).
func (m *Manager) CreateCheckpoint(ctx context.Context, workspaceID, sid, turnID, summary string) (*Checkpoint, error) {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return nil, err
	}
	ref, err := runGit(ctx, root, "stash", "create", "pocketide:"+turnID)
	if err != nil {
		return nil, err
	}
	ref = strings.TrimSpace(ref)
	if ref == "" {
		ref, _ = runGit(ctx, root, "rev-parse", "HEAD")
		ref = strings.TrimSpace(ref)
	}
	cp := Checkpoint{
		ID:        fmt.Sprintf("cp_%d", time.Now().UnixMilli()),
		SessionID: sid,
		TurnID:    turnID,
		CreatedAt: time.Now().UnixMilli(),
		GitRef:    ref,
		Summary:   summary,
	}
	m.mu.Lock()
	m.checkpoints[sid] = append(m.checkpoints[sid], cp)
	m.mu.Unlock()
	return &cp, nil
}

// RunCommand streams stdout/stderr chunks to onOutput and supports TerminalInput / Ctrl-C (F026–F029).
func (m *Manager) RunCommand(
	ctx context.Context,
	workspaceID string,
	terminalID string,
	command string,
	onOutput func(chunk []byte, isStderr bool),
) error {
	root, err := m.WorkspacePath(workspaceID)
	if err != nil {
		return err
	}
	cctx, cancel := context.WithCancel(ctx)
	var cmd *exec.Cmd
	if runtime.GOOS == "windows" {
		cmd = exec.CommandContext(cctx, "powershell", "-NoProfile", "-Command", command)
	} else {
		cmd = exec.CommandContext(cctx, "sh", "-lc", command)
	}
	cmd.Dir = root
	stdin, err := cmd.StdinPipe()
	if err != nil {
		cancel()
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		cancel()
		return err
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		cancel()
		return err
	}
	if err := cmd.Start(); err != nil {
		cancel()
		return err
	}

	m.mu.Lock()
	m.terminals[terminalID] = &terminalProcess{id: terminalID, cmd: cmd, stdin: stdin, cancel: cancel}
	m.mu.Unlock()
	defer func() {
		cancel()
		m.mu.Lock()
		delete(m.terminals, terminalID)
		m.mu.Unlock()
	}()

	var wg sync.WaitGroup
	streamPipe := func(r io.Reader, isErr bool) {
		defer wg.Done()
		buf := make([]byte, 4096)
		for {
			n, err := r.Read(buf)
			if n > 0 {
				cp := make([]byte, n)
				copy(cp, buf[:n])
				onOutput(cp, isErr)
			}
			if err != nil {
				return
			}
		}
	}
	wg.Add(2)
	go streamPipe(stdout, false)
	go streamPipe(stderr, true)
	wg.Wait()
	return cmd.Wait()
}

func (m *Manager) SendTerminalInput(terminalID string, data []byte) error {
	m.mu.RLock()
	tp, ok := m.terminals[terminalID]
	m.mu.RUnlock()
	if !ok {
		return fmt.Errorf("terminal %s not running", terminalID)
	}
	// Handle Ctrl-C (0x03) cleanly on all platforms.
	if bytes.Contains(data, []byte{0x03}) {
		tp.cancel()
		return nil
	}
	_, err := tp.stdin.Write(data)
	return err
}

func probeGitQuick(dir string) (string, bool) {
	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()
	branch, err := runGit(ctx, dir, "rev-parse", "--abbrev-ref", "HEAD")
	if err != nil {
		return "", false
	}
	st, _ := runGit(ctx, dir, "status", "--porcelain")
	return strings.TrimSpace(branch), strings.TrimSpace(st) != ""
}

func runGit(ctx context.Context, dir string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, "git", args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	return string(out), err
}

// ParseGoTestOutput converts `go test -v` output into structured TestResult cases (F030).
func ParseGoTestOutput(command, raw string, durationMs uint64) *pb.TestResult {
	res := &pb.TestResult{
		RunId:      fmt.Sprintf("test_%d", time.Now().UnixMilli()),
		Command:    command,
		DurationMs: durationMs,
	}
	scanner := bufio.NewScanner(strings.NewReader(raw))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		switch {
		case strings.HasPrefix(line, "--- PASS:"):
			fields := strings.Fields(line)
			name := "test"
			if len(fields) >= 3 {
				name = fields[2]
			}
			res.Passed++
			res.Cases = append(res.Cases, &pb.TestCaseResult{Name: name, Status: "passed"})
		case strings.HasPrefix(line, "--- FAIL:"):
			fields := strings.Fields(line)
			name := "test"
			if len(fields) >= 3 {
				name = fields[2]
			}
			res.Failed++
			res.Cases = append(res.Cases, &pb.TestCaseResult{Name: name, Status: "failed"})
		case strings.HasPrefix(line, "--- SKIP:"):
			fields := strings.Fields(line)
			name := "test"
			if len(fields) >= 3 {
				name = fields[2]
			}
			res.Skipped++
			res.Cases = append(res.Cases, &pb.TestCaseResult{Name: name, Status: "skipped"})
		}
	}
	return res
}

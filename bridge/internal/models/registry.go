package models

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"sync"
	"time"

	pb "github.com/pocketide/pocketide/protocol/gen/go/pocketide/v1"
	"google.golang.org/protobuf/proto"
)

var defaultEfforts = []string{"minimal", "low", "medium", "high"}

type CustomModelRecord struct {
	ID                      string   `json:"id"`
	DisplayName             string   `json:"display_name"`
	Provider                string   `json:"provider"`
	ProviderLabel           string   `json:"provider_label"`
	Endpoint                string   `json:"endpoint"`
	APIKeyEnv               string   `json:"api_key_env,omitempty"`
	SpeedLabel              string   `json:"speed_label,omitempty"`
	ContextWindow           uint32   `json:"context_window,omitempty"`
	CostLabel               string   `json:"cost_label,omitempty"`
	SupportsReasoningEffort bool     `json:"supports_reasoning_effort"`
	SupportedEfforts        []string `json:"supported_efforts,omitempty"`
	SupportsVision          bool     `json:"supports_vision"`
	IsPinned                bool     `json:"is_pinned"`
	IsEnabled               bool     `json:"is_enabled"`
}

type EndpointProbe struct {
	BaseURL string
	APIKey  string
	Label   string
}

// Registry discovers Cursor built-in models, Cursor settings.json custom models,
// Cursor CLI models, local OpenAI-compatible proxies (127.0.0.1:10100, LM Studio),
// Ollama local models, and user-managed custom models persisted in ~/.pocketide/custom_models.json.
type Registry struct {
	mu            sync.RWMutex
	storePath     string
	customRecords map[string]CustomModelRecord
	catalog       []*pb.ModelInfo
	httpClient    *http.Client
}

func NewRegistry(storePath string) *Registry {
	r := &Registry{
		storePath:     storePath,
		customRecords: map[string]CustomModelRecord{},
		httpClient:    &http.Client{Timeout: 1200 * time.Millisecond},
	}
	r.loadCustomRecords()
	r.catalog = r.mergeLocked(nil)
	return r
}

func (r *Registry) List() []*pb.ModelInfo {
	r.mu.RLock()
	defer r.mu.RUnlock()
	out := make([]*pb.ModelInfo, len(r.catalog))
	for i, m := range r.catalog {
		out[i] = proto.Clone(m).(*pb.ModelInfo)
	}
	return out
}

func (r *Registry) Get(modelID string) (*pb.ModelInfo, string) {
	r.mu.RLock()
	defer r.mu.RUnlock()
	var apiKeyEnv string
	if rec, ok := r.customRecords[modelID]; ok {
		apiKeyEnv = rec.APIKeyEnv
	}
	for _, m := range r.catalog {
		if m.Id == modelID {
			return proto.Clone(m).(*pb.ModelInfo), apiKeyEnv
		}
	}
	return nil, apiKeyEnv
}

func (r *Registry) UpsertCustom(model *pb.ModelInfo, apiKeyEnv string) ([]*pb.ModelInfo, error) {
	if model == nil || strings.TrimSpace(model.Id) == "" {
		return nil, fmt.Errorf("custom model id is required")
	}
	rec := CustomModelRecord{
		ID:                      strings.TrimSpace(model.Id),
		DisplayName:             fallback(strings.TrimSpace(model.DisplayName), strings.TrimSpace(model.Id)),
		Provider:                fallback(strings.TrimSpace(model.Provider), "openai-compatible"),
		ProviderLabel:           fallback(strings.TrimSpace(model.ProviderLabel), "Custom Model"),
		Endpoint:                strings.TrimRight(strings.TrimSpace(model.Endpoint), "/"),
		APIKeyEnv:               strings.TrimSpace(apiKeyEnv),
		SpeedLabel:              fallback(strings.TrimSpace(model.SpeedLabel), "Custom"),
		ContextWindow:           model.ContextWindow,
		CostLabel:               fallback(strings.TrimSpace(model.CostLabel), "BYOK"),
		SupportsReasoningEffort: model.SupportsReasoningEffort,
		SupportedEfforts:        model.SupportedEfforts,
		SupportsVision:          model.SupportsVision,
		IsPinned:                model.IsPinned,
		IsEnabled:               model.IsEnabled,
	}
	if rec.ContextWindow == 0 {
		rec.ContextWindow = 200_000
	}
	if len(rec.SupportedEfforts) == 0 && rec.SupportsReasoningEffort {
		rec.SupportedEfforts = defaultEfforts
	}

	r.mu.Lock()
	r.customRecords[rec.ID] = rec
	r.saveCustomRecordsLocked()
	r.catalog = r.mergeLocked(r.catalog)
	out := make([]*pb.ModelInfo, len(r.catalog))
	for i, m := range r.catalog {
		out[i] = proto.Clone(m).(*pb.ModelInfo)
	}
	r.mu.Unlock()
	return out, nil
}

func (r *Registry) DeleteCustom(modelID string) ([]*pb.ModelInfo, error) {
	r.mu.Lock()
	delete(r.customRecords, modelID)
	r.saveCustomRecordsLocked()
	// Rebuild without deleted custom item.
	var kept []*pb.ModelInfo
	for _, m := range r.catalog {
		if m.Id == modelID && m.Source == "user-added" {
			continue
		}
		kept = append(kept, m)
	}
	r.catalog = r.mergeLocked(kept)
	out := make([]*pb.ModelInfo, len(r.catalog))
	for i, m := range r.catalog {
		out[i] = proto.Clone(m).(*pb.ModelInfo)
	}
	r.mu.Unlock()
	return out, nil
}

// Refresh probes Cursor settings.json, Cursor CLI (`agent models`), configured proxies,
// local OpenCodex/LM Studio endpoints, and Ollama concurrently.
func (r *Registry) Refresh(ctx context.Context, probeLocal bool, extraEndpoints []EndpointProbe) []*pb.ModelInfo {
	var discovered []*pb.ModelInfo
	var mu sync.Mutex
	var wg sync.WaitGroup

	addAll := func(items []*pb.ModelInfo) {
		if len(items) == 0 {
			return
		}
		mu.Lock()
		discovered = append(discovered, items...)
		mu.Unlock()
	}

	settingsModels, settingsEndpoints := readCursorSettingsModels()
	addAll(settingsModels)

	if probeLocal {
		// Probe Cursor CLI `agent models` if available.
		wg.Add(1)
		go func() {
			defer wg.Done()
			addAll(probeCursorCLIModels(ctx))
		}()

		probes := append([]EndpointProbe{}, settingsEndpoints...)
		probes = append(probes, extraEndpoints...)
		if base := os.Getenv("POCKETIDE_CUSTOM_API_BASE"); base != "" {
			probes = append(probes, EndpointProbe{BaseURL: base, APIKey: os.Getenv("POCKETIDE_CUSTOM_API_KEY"), Label: "Custom Proxy"})
		}
		probes = append(probes,
			EndpointProbe{BaseURL: "http://127.0.0.1:10100/v1", APIKey: os.Getenv("OPENCODEX_API_KEY"), Label: "Local OpenCodex Proxy"},
			EndpointProbe{BaseURL: "http://127.0.0.1:1234/v1", Label: "LM Studio Local"},
		)

		seenURL := map[string]bool{}
		for _, p := range probes {
			clean := strings.TrimRight(p.BaseURL, "/")
			if clean == "" || seenURL[clean] {
				continue
			}
			seenURL[clean] = true
			probe := p
			probe.BaseURL = clean
			wg.Add(1)
			go func() {
				defer wg.Done()
				addAll(r.probeOpenAICompatible(ctx, probe))
			}()
		}

		wg.Add(1)
		go func() {
			defer wg.Done()
			addAll(r.probeOllama(ctx))
		}()
		wg.Wait()
	}

	r.mu.Lock()
	r.catalog = r.mergeLocked(discovered)
	out := make([]*pb.ModelInfo, len(r.catalog))
	for i, m := range r.catalog {
		out[i] = proto.Clone(m).(*pb.ModelInfo)
	}
	r.mu.Unlock()
	return out
}

func (r *Registry) mergeLocked(discovered []*pb.ModelInfo) []*pb.ModelInfo {
	byID := map[string]*pb.ModelInfo{}
	for _, m := range BuiltinModels() {
		byID[m.Id] = m
	}
	for _, m := range discovered {
		if m == nil || m.Id == "" {
			continue
		}
		if existing, ok := byID[m.Id]; !ok || (m.IsCustom && !existing.IsCustom) {
			byID[m.Id] = proto.Clone(m).(*pb.ModelInfo)
		}
	}
	for _, rec := range r.customRecords {
		byID[rec.ID] = &pb.ModelInfo{
			Id:                      rec.ID,
			DisplayName:             rec.DisplayName,
			SpeedLabel:              rec.SpeedLabel,
			ContextWindow:           rec.ContextWindow,
			CostLabel:               rec.CostLabel,
			SupportsReasoningEffort: rec.SupportsReasoningEffort,
			Provider:                rec.Provider,
			ProviderLabel:           rec.ProviderLabel,
			Endpoint:                rec.Endpoint,
			IsCustom:                true,
			IsPinned:                rec.IsPinned,
			IsEnabled:               rec.IsEnabled,
			SupportedEfforts:        rec.SupportedEfforts,
			SupportsVision:          rec.SupportsVision,
			Source:                  "user-added",
		}
	}
	out := make([]*pb.ModelInfo, 0, len(byID))
	for _, m := range byID {
		out = append(out, m)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].IsPinned != out[j].IsPinned {
			return out[i].IsPinned
		}
		if out[i].IsCustom != out[j].IsCustom {
			return out[i].IsCustom
		}
		return out[i].DisplayName < out[j].DisplayName
	})
	return out
}

func BuiltinModels() []*pb.ModelInfo {
	return []*pb.ModelInfo{
		{
			Id: "auto", DisplayName: "Auto (Cursor Smart Router)", SpeedLabel: "Adaptive", ContextWindow: 200_000, CostLabel: "$",
			Provider: "cursor-builtin", ProviderLabel: "Cursor", IsPinned: true, IsEnabled: true, SupportsVision: true, Source: "builtin",
		},
		{
			Id: "composer-2.5", DisplayName: "Composer 2.5", SpeedLabel: "Fast", ContextWindow: 200_000, CostLabel: "$$",
			SupportsReasoningEffort: true, SupportedEfforts: []string{"low", "medium", "high"},
			Provider: "cursor-builtin", ProviderLabel: "Cursor", IsPinned: true, IsEnabled: true, SupportsVision: true, Source: "builtin",
		},
		{
			Id: "sonnet-4", DisplayName: "Claude Sonnet 4", SpeedLabel: "Balanced", ContextWindow: 200_000, CostLabel: "$$",
			SupportsReasoningEffort: true, SupportedEfforts: []string{"low", "medium", "high"},
			Provider: "anthropic", ProviderLabel: "Anthropic", IsEnabled: true, SupportsVision: true, Source: "builtin",
		},
		{
			Id: "gpt-5-codex", DisplayName: "GPT-5 Codex", SpeedLabel: "Deep", ContextWindow: 256_000, CostLabel: "$$$",
			SupportsReasoningEffort: true, SupportedEfforts: []string{"minimal", "low", "medium", "high", "max"},
			Provider: "openai", ProviderLabel: "OpenAI", IsEnabled: true, SupportsVision: true, Source: "builtin",
		},
		{
			Id: "gemini-2.5-pro", DisplayName: "Gemini 2.5 Pro", SpeedLabel: "1M Context", ContextWindow: 1_000_000, CostLabel: "$$",
			SupportsReasoningEffort: true, SupportedEfforts: []string{"low", "medium", "high"},
			Provider: "gemini", ProviderLabel: "Google", IsEnabled: true, SupportsVision: true, Source: "builtin",
		},
	}
}

func cursorSettingsPath() string {
	home, _ := os.UserHomeDir()
	switch runtime.GOOS {
	case "windows":
		appData := os.Getenv("APPDATA")
		if appData == "" {
			appData = filepath.Join(home, "AppData", "Roaming")
		}
		return filepath.Join(appData, "Cursor", "User", "settings.json")
	case "darwin":
		return filepath.Join(home, "Library", "Application Support", "Cursor", "User", "settings.json")
	default:
		return filepath.Join(home, ".config", "Cursor", "User", "settings.json")
	}
}

var (
	jsonCommentRe       = regexp.MustCompile(`(?m)//.*$`)
	jsonTrailingCommaRe = regexp.MustCompile(`,\s*([}\]])`)
	reasoningModelRe    = regexp.MustCompile(`(?i)reasoning|pro|opus|sonnet|neon|argon|o3|o4|r1|max|composer|codex`)
)

func readCursorSettingsModels() ([]*pb.ModelInfo, []EndpointProbe) {
	raw, err := os.ReadFile(cursorSettingsPath())
	if err != nil {
		return nil, nil
	}
	clean := jsonCommentRe.ReplaceAllString(string(raw), "")
	clean = jsonTrailingCommaRe.ReplaceAllString(clean, "$1")
	var parsed map[string]any
	if err := json.Unmarshal([]byte(clean), &parsed); err != nil {
		return nil, nil
	}

	var endpoints []EndpointProbe
	baseURL := ""
	if v, ok := parsed["cursor.openaiBaseUrl"].(string); ok && v != "" {
		baseURL = strings.TrimRight(v, "/")
	} else if v, ok := parsed["openai.baseUrl"].(string); ok && v != "" {
		baseURL = strings.TrimRight(v, "/")
	}
	if baseURL != "" {
		endpoints = append(endpoints, EndpointProbe{BaseURL: baseURL, Label: "Cursor Custom Base URL"})
	}

	var models []*pb.ModelInfo
	for _, key := range []string{"cursor.customModels", "cursor.models"} {
		arr, ok := parsed[key].([]any)
		if !ok {
			continue
		}
		for _, item := range arr {
			id := ""
			switch t := item.(type) {
			case string:
				id = t
			case map[string]any:
				if s, ok := t["id"].(string); ok {
					id = s
				}
			}
			if id == "" {
				continue
			}
			models = append(models, &pb.ModelInfo{
				Id: id, DisplayName: id, SpeedLabel: "Custom", ContextWindow: 200_000, CostLabel: "BYOK",
				SupportsReasoningEffort: reasoningModelRe.MatchString(id), SupportedEfforts: defaultEfforts,
				Provider: "openai-compatible", ProviderLabel: "Cursor Custom", Endpoint: baseURL,
				IsCustom: true, IsEnabled: true, SupportsVision: true, Source: "cursor-settings",
			})
		}
	}
	return models, endpoints
}

func (r *Registry) probeOpenAICompatible(ctx context.Context, probe EndpointProbe) []*pb.ModelInfo {
	url := probe.BaseURL
	if !strings.HasSuffix(url, "/models") {
		url += "/models"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil
	}
	if probe.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+probe.APIKey)
	}
	resp, err := r.httpClient.Do(req)
	if err != nil || resp.StatusCode != http.StatusOK {
		if resp != nil {
			_ = resp.Body.Close()
		}
		return nil
	}
	defer resp.Body.Close()
	var payload struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 2<<20)).Decode(&payload); err != nil {
		return nil
	}
	provider := "openai-compatible"
	if strings.Contains(probe.BaseURL, "127.0.0.1") || strings.Contains(probe.BaseURL, "localhost") {
		provider = "local-proxy"
	}
	out := make([]*pb.ModelInfo, 0, len(payload.Data))
	for _, m := range payload.Data {
		if m.ID == "" {
			continue
		}
		out = append(out, &pb.ModelInfo{
			Id: m.ID, DisplayName: m.ID, SpeedLabel: "Local/Proxy", ContextWindow: 200_000, CostLabel: "Custom",
			SupportsReasoningEffort: reasoningModelRe.MatchString(m.ID), SupportedEfforts: defaultEfforts,
			Provider: provider, ProviderLabel: probe.Label, Endpoint: probe.BaseURL,
			IsCustom: true, IsEnabled: true, SupportsVision: true, Source: "local-proxy",
		})
	}
	return out
}

func (r *Registry) probeOllama(ctx context.Context) []*pb.ModelInfo {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, "http://127.0.0.1:11434/api/tags", nil)
	if err != nil {
		return nil
	}
	resp, err := r.httpClient.Do(req)
	if err != nil || resp.StatusCode != http.StatusOK {
		if resp != nil {
			_ = resp.Body.Close()
		}
		return nil
	}
	defer resp.Body.Close()
	var payload struct {
		Models []struct {
			Name string `json:"name"`
		} `json:"models"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&payload); err != nil {
		return nil
	}
	out := make([]*pb.ModelInfo, 0, len(payload.Models))
	for _, m := range payload.Models {
		if m.Name == "" {
			continue
		}
		out = append(out, &pb.ModelInfo{
			Id: "ollama/" + m.Name, DisplayName: m.Name, SpeedLabel: "Local", ContextWindow: 128_000, CostLabel: "Free",
			SupportsReasoningEffort: reasoningModelRe.MatchString(m.Name), SupportedEfforts: defaultEfforts,
			Provider: "ollama", ProviderLabel: "Ollama Local", Endpoint: "http://127.0.0.1:11434/v1",
			IsCustom: true, IsEnabled: true, Source: "ollama",
		})
	}
	return out
}

func probeCursorCLIModels(ctx context.Context) []*pb.ModelInfo {
	bin := FindCursorCLIBinary()
	if bin == "" {
		return nil
	}
	cctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	outBytes, err := exec.CommandContext(cctx, bin, "models").Output()
	if err != nil {
		return nil
	}
	var out []*pb.ModelInfo
	scanner := bufio.NewScanner(bytes.NewReader(outBytes))
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "Available") || strings.HasPrefix(line, "---") {
			continue
		}
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		id := strings.TrimRight(fields[0], ",:")
		if id == "" {
			continue
		}
		out = append(out, &pb.ModelInfo{
			Id: id, DisplayName: id, SpeedLabel: "Cursor CLI", ContextWindow: 200_000, CostLabel: "$$",
			SupportsReasoningEffort: reasoningModelRe.MatchString(id), SupportedEfforts: defaultEfforts,
			Provider: "cursor-cli", ProviderLabel: "Cursor CLI", IsEnabled: true, SupportsVision: true, Source: "cli",
		})
	}
	return out
}

func FindCursorCLIBinary() string {
	for _, name := range []string{"agent", "cursor-agent"} {
		if p, err := exec.LookPath(name); err == nil {
			return p
		}
	}
	return ""
}

// StreamOpenAICompatible streams chat completions from a custom OpenAI-compatible model endpoint.
func StreamOpenAICompatible(
	ctx context.Context,
	model *pb.ModelInfo,
	apiKey string,
	systemPrompt string,
	userPrompt string,
	reasoningEffort string,
	onDelta func(text string),
) (string, error) {
	base := strings.TrimRight(model.Endpoint, "/")
	if base == "" {
		return "", fmt.Errorf("model %s has no custom endpoint configured", model.Id)
	}
	reqBody := map[string]any{
		"model":  strings.TrimPrefix(model.Id, "ollama/"),
		"stream": true,
		"messages": []map[string]string{
			{"role": "system", "content": systemPrompt},
			{"role": "user", "content": userPrompt},
		},
	}
	if model.SupportsReasoningEffort && reasoningEffort != "" {
		reqBody["reasoning_effort"] = reasoningEffort
	}
	bodyBytes, err := json.Marshal(reqBody)
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, base+"/chat/completions", bytes.NewReader(bodyBytes))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		errBody, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return "", fmt.Errorf("custom model HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(errBody)))
	}

	var full strings.Builder
	scanner := bufio.NewScanner(resp.Body)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if !strings.HasPrefix(line, "data:") {
			continue
		}
		payload := strings.TrimSpace(strings.TrimPrefix(line, "data:"))
		if payload == "[DONE]" {
			break
		}
		var chunk struct {
			Choices []struct {
				Delta struct {
					Content string `json:"content"`
				} `json:"delta"`
			} `json:"choices"`
		}
		if err := json.Unmarshal([]byte(payload), &chunk); err == nil && len(chunk.Choices) > 0 {
			d := chunk.Choices[0].Delta.Content
			if d != "" {
				full.WriteString(d)
				onDelta(d)
			}
		}
	}
	return full.String(), scanner.Err()
}

func (r *Registry) loadCustomRecords() {
	if r.storePath == "" {
		return
	}
	raw, err := os.ReadFile(r.storePath)
	if err != nil {
		return
	}
	var list []CustomModelRecord
	if err := json.Unmarshal(raw, &list); err != nil {
		return
	}
	for _, rec := range list {
		if rec.ID != "" {
			r.customRecords[rec.ID] = rec
		}
	}
}

func (r *Registry) saveCustomRecordsLocked() {
	if r.storePath == "" {
		return
	}
	_ = os.MkdirAll(filepath.Dir(r.storePath), 0o700)
	list := make([]CustomModelRecord, 0, len(r.customRecords))
	for _, rec := range r.customRecords {
		list = append(list, rec)
	}
	sort.Slice(list, func(i, j int) bool { return list[i].ID < list[j].ID })
	if b, err := json.MarshalIndent(list, "", "  "); err == nil {
		_ = os.WriteFile(r.storePath, b, 0o600)
	}
}

func fallback(val, def string) string {
	if val != "" {
		return val
	}
	return def
}

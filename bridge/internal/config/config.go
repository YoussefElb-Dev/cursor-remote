package config

import (
	"bufio"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/pocketide/pocketide/bridge/internal/models"
	"github.com/pocketide/pocketide/bridge/internal/policy"
)

// Config represents ~/.pocketide/config.toml.
type Config struct {
	MachineID          string                 `json:"machine_id"`
	MachineName        string                 `json:"machine_name"`
	TCPAddr            string                 `json:"tcp_addr"`
	HTTPAddr           string                 `json:"http_addr"`
	RelayURL           string                 `json:"relay_url"`
	DataDir            string                 `json:"data_dir"`
	Workspaces         []string               `json:"workspaces"`
	DefaultAdapter     string                 `json:"default_adapter"`
	TelemetryEnabled   bool                   `json:"telemetry_enabled"`
	StartAtLogin       bool                   `json:"start_at_login"`
	HoldPowerAssertion bool                   `json:"hold_power_assertion"`
	Policy             policy.RuleSet         `json:"policy"`
	CustomEndpoints    []models.EndpointProbe `json:"custom_endpoints"`
}

func DefaultDataDir() string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ".pocketide"
	}
	return filepath.Join(home, ".pocketide")
}

func DefaultConfigPath() string {
	return filepath.Join(DefaultDataDir(), "config.toml")
}

func Default() Config {
	hostname, _ := os.Hostname()
	if hostname == "" {
		hostname = "Workstation"
	}
	cwd, _ := os.Getwd()
	var ws []string
	if cwd != "" {
		ws = append(ws, cwd)
	}
	return Config{
		MachineID:          "bridge-" + strings.ToLower(strings.ReplaceAll(hostname, " ", "-")),
		MachineName:        hostname,
		TCPAddr:            "0.0.0.0:49200",
		HTTPAddr:           "0.0.0.0:49201",
		RelayURL:           os.Getenv("POCKETIDE_RELAY_URL"),
		DataDir:            DefaultDataDir(),
		Workspaces:         ws,
		DefaultAdapter:     "cursor-cli",
		TelemetryEnabled:   false,
		StartAtLogin:       false,
		HoldPowerAssertion: true,
		Policy: policy.RuleSet{
			AllowCommands:      []string{"git status", "git diff", "go test"},
			DenyCommands:       []string{"rm -rf /", ":(){ :|:& };:"},
			BlockSecrets:       false,
			ApprovalTimeoutSec: 180,
		},
	}
}

// Load reads a TOML config file (falling back to defaults if absent).
func Load(path string) (Config, error) {
	cfg := Default()
	if path == "" {
		path = DefaultConfigPath()
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return cfg, nil
		}
		return cfg, err
	}
	section := ""
	var currentEndpoint *models.EndpointProbe
	flushEndpoint := func() {
		if currentEndpoint != nil && currentEndpoint.BaseURL != "" {
			cfg.CustomEndpoints = append(cfg.CustomEndpoints, *currentEndpoint)
		}
		currentEndpoint = nil
	}

	scanner := bufio.NewScanner(strings.NewReader(string(raw)))
	for scanner.Scan() {
		line := strings.TrimSpace(stripTOMLComment(scanner.Text()))
		if line == "" {
			continue
		}
		if line == "[[custom_endpoints]]" {
			flushEndpoint()
			section = "custom_endpoints"
			currentEndpoint = &models.EndpointProbe{Label: "Custom Endpoint"}
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			flushEndpoint()
			section = strings.TrimSpace(line[1 : len(line)-1])
			continue
		}
		eq := strings.IndexByte(line, '=')
		if eq <= 0 {
			continue
		}
		key := strings.TrimSpace(line[:eq])
		val := strings.TrimSpace(line[eq+1:])

		switch section {
		case "":
			switch key {
			case "machine_id":
				cfg.MachineID = unquoteTOML(val)
			case "machine_name":
				cfg.MachineName = unquoteTOML(val)
			case "tcp_addr":
				cfg.TCPAddr = unquoteTOML(val)
			case "http_addr":
				cfg.HTTPAddr = unquoteTOML(val)
			case "relay_url":
				cfg.RelayURL = unquoteTOML(val)
			case "data_dir":
				cfg.DataDir = unquoteTOML(val)
			case "default_adapter":
				cfg.DefaultAdapter = unquoteTOML(val)
			case "workspaces":
				cfg.Workspaces = parseStringArray(val)
			case "telemetry_enabled":
				cfg.TelemetryEnabled = parseBool(val)
			case "start_at_login":
				cfg.StartAtLogin = parseBool(val)
			case "hold_power_assertion":
				cfg.HoldPowerAssertion = parseBool(val)
			}
		case "policy", "team_policy":
			switch key {
			case "allow_commands":
				cfg.Policy.AllowCommands = parseStringArray(val)
			case "deny_commands":
				cfg.Policy.DenyCommands = parseStringArray(val)
			case "mandatory_team_deny":
				cfg.Policy.MandatoryTeamDeny = parseStringArray(val)
			case "network_allowlist":
				cfg.Policy.NetworkAllowlist = parseStringArray(val)
			case "block_secrets":
				cfg.Policy.BlockSecrets = parseBool(val)
			case "approval_timeout_sec":
				if n, err := strconv.Atoi(val); err == nil && n > 0 {
					cfg.Policy.ApprovalTimeoutSec = n
				}
			}
		case "custom_endpoints":
			if currentEndpoint != nil {
				switch key {
				case "base_url":
					currentEndpoint.BaseURL = unquoteTOML(val)
				case "label":
					currentEndpoint.Label = unquoteTOML(val)
				case "api_key_env":
					currentEndpoint.APIKey = os.Getenv(unquoteTOML(val))
				}
			}
		}
	}
	flushEndpoint()
	return cfg, scanner.Err()
}

func stripTOMLComment(s string) string {
	inQuotes := false
	for i := 0; i < len(s); i++ {
		if s[i] == '"' && (i == 0 || s[i-1] != '\\') {
			inQuotes = !inQuotes
		}
		if s[i] == '#' && !inQuotes {
			return s[:i]
		}
	}
	return s
}

func unquoteTOML(s string) string {
	s = strings.TrimSpace(s)
	if len(s) >= 2 && ((s[0] == '"' && s[len(s)-1] == '"') || (s[0] == '\'' && s[len(s)-1] == '\'')) {
		return s[1 : len(s)-1]
	}
	return s
}

func parseBool(s string) bool {
	return strings.EqualFold(strings.TrimSpace(s), "true")
}

func parseStringArray(s string) []string {
	s = strings.TrimSpace(s)
	s = strings.TrimPrefix(s, "[")
	s = strings.TrimSuffix(s, "]")
	if strings.TrimSpace(s) == "" {
		return nil
	}
	parts := strings.Split(s, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if v := unquoteTOML(p); v != "" {
			out = append(out, v)
		}
	}
	return out
}

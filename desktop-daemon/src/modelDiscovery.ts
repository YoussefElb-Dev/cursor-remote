import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import type { ModelDescriptor, ReasoningEffort } from '@cursor-remote/protocol';

const DEFAULT_EFFORTS: ReasoningEffort[] = ['minimal', 'low', 'medium', 'high'];

function getCursorSettingsPath(): string {
  const home = os.homedir();
  if (process.platform === 'win32') {
    return path.join(process.env.APPDATA ?? path.join(home, 'AppData', 'Roaming'), 'Cursor', 'User', 'settings.json');
  }
  if (process.platform === 'darwin') {
    return path.join(home, 'Library', 'Application Support', 'Cursor', 'User', 'settings.json');
  }
  return path.join(home, '.config', 'Cursor', 'User', 'settings.json');
}

async function fetchJsonWithTimeout<T>(url: string, headers: Record<string, string> = {}, timeoutMs = 1500): Promise<T | null> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetch(url, { headers, signal: controller.signal });
    if (!res.ok) return null;
    return (await res.json()) as T;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

export interface DiscoveredProviderEndpoint {
  baseUrl: string;
  apiKey?: string;
  label: string;
}

export async function readCursorCustomSettings(): Promise<{
  customModels: ModelDescriptor[];
  endpoints: DiscoveredProviderEndpoint[];
}> {
  const customModels: ModelDescriptor[] = [];
  const endpoints: DiscoveredProviderEndpoint[] = [];
  const settingsPath = getCursorSettingsPath();

  try {
    const raw = await fs.readFile(settingsPath, 'utf8');
    const stripped = raw.replace(/\/\/.*$/gm, '').replace(/,\s*([}\]])/g, '$1');
    const parsed = JSON.parse(stripped) as Record<string, unknown>;

    const baseUrl = typeof parsed['cursor.openaiBaseUrl'] === 'string'
      ? parsed['cursor.openaiBaseUrl']
      : typeof parsed['openai.baseUrl'] === 'string'
        ? parsed['openai.baseUrl']
        : undefined;

    if (baseUrl) {
      endpoints.push({ baseUrl: baseUrl.replace(/\/$/, ''), label: 'Cursor Custom Base URL' });
    }

    const configuredNames = parsed['cursor.customModels'] ?? parsed['cursor.models'];
    if (Array.isArray(configuredNames)) {
      for (const entry of configuredNames) {
        const id = typeof entry === 'string' ? entry : typeof (entry as { id?: string })?.id === 'string' ? (entry as { id: string }).id : null;
        if (!id) continue;
        customModels.push({
          id,
          displayName: id,
          provider: 'openai-compatible',
          providerLabel: 'Cursor Custom',
          endpoint: baseUrl,
          contextWindow: 200_000,
          supportsReasoningEffort: true,
          supportedEfforts: DEFAULT_EFFORTS,
          supportsVision: true,
          isCustom: true,
          isEnabled: true,
          source: 'cursor-settings',
        });
      }
    }
  } catch {
    // Cursor settings.json may not exist on headless servers.
  }

  return { customModels, endpoints };
}

async function probeOpenAICompatibleEndpoint(ep: DiscoveredProviderEndpoint): Promise<ModelDescriptor[]> {
  const url = ep.baseUrl.endsWith('/models') ? ep.baseUrl : `${ep.baseUrl.replace(/\/$/, '')}/models`;
  const headers: Record<string, string> = {};
  if (ep.apiKey) headers.Authorization = `Bearer ${ep.apiKey}`;
  const data = await fetchJsonWithTimeout<{ data?: Array<{ id: string; owned_by?: string }> }>(url, headers);
  if (!data?.data || !Array.isArray(data.data)) return [];

  return data.data.map((m) => ({
    id: m.id,
    displayName: m.id,
    provider: ep.baseUrl.includes('127.0.0.1') || ep.baseUrl.includes('localhost') ? 'local-proxy' : 'openai-compatible',
    providerLabel: ep.label,
    endpoint: ep.baseUrl,
    contextWindow: 200_000,
    supportsReasoningEffort: /reasoning|pro|opus|sonnet|neon|argon|o3|o4|r1|max/i.test(m.id),
    supportedEfforts: DEFAULT_EFFORTS,
    supportsVision: true,
    isCustom: true,
    isEnabled: true,
    source: 'local-proxy',
  }));
}

async function probeOllama(): Promise<ModelDescriptor[]> {
  const data = await fetchJsonWithTimeout<{ models?: Array<{ name: string }> }>('http://127.0.0.1:11434/api/tags');
  if (!data?.models) return [];
  return data.models.map((m) => ({
    id: `ollama/${m.name}`,
    displayName: m.name,
    provider: 'ollama',
    providerLabel: 'Ollama Local',
    endpoint: 'http://127.0.0.1:11434/v1',
    contextWindow: 128_000,
    supportsReasoningEffort: /r1|qwen3|deepseek|gpt-oss/i.test(m.name),
    supportedEfforts: DEFAULT_EFFORTS,
    supportsVision: /vl|vision|llava|gemma/i.test(m.name),
    isCustom: true,
    isEnabled: true,
    source: 'ollama',
  }));
}

export function getBuiltinModels(): ModelDescriptor[] {
  return [
    {
      id: 'cursor-auto',
      displayName: 'Auto (Cursor Smart Router)',
      provider: 'cursor-builtin',
      providerLabel: 'Cursor',
      contextWindow: 200_000,
      supportsReasoningEffort: false,
      supportsVision: true,
      isCustom: false,
      isEnabled: true,
      isPinned: true,
      source: 'builtin',
    },
    {
      id: 'claude-4-sonnet',
      displayName: 'Claude 4 Sonnet',
      provider: 'anthropic',
      providerLabel: 'Anthropic',
      contextWindow: 200_000,
      supportsReasoningEffort: true,
      supportedEfforts: ['low', 'medium', 'high'],
      supportsVision: true,
      isCustom: false,
      isEnabled: true,
      isPinned: true,
      source: 'builtin',
    },
    {
      id: 'gpt-5-codex',
      displayName: 'GPT-5 Codex',
      provider: 'openai',
      providerLabel: 'OpenAI',
      contextWindow: 256_000,
      supportsReasoningEffort: true,
      supportedEfforts: ['minimal', 'low', 'medium', 'high', 'max'],
      supportsVision: true,
      isCustom: false,
      isEnabled: true,
      source: 'builtin',
    },
    {
      id: 'gemini-2.5-pro',
      displayName: 'Gemini 2.5 Pro',
      provider: 'gemini',
      providerLabel: 'Google',
      contextWindow: 1_000_000,
      supportsReasoningEffort: true,
      supportedEfforts: ['low', 'medium', 'high'],
      supportsVision: true,
      supportsAudio: true,
      isCustom: false,
      isEnabled: true,
      source: 'builtin',
    },
  ];
}

export function deduplicateModels(lists: ModelDescriptor[][]): ModelDescriptor[] {
  const map = new Map<string, ModelDescriptor>();
  for (const list of lists) {
    for (const model of list) {
      const existing = map.get(model.id);
      if (!existing || (model.isCustom && !existing.isCustom)) {
        map.set(model.id, model);
      }
    }
  }
  return Array.from(map.values()).sort((a, b) => {
    if (Boolean(a.isPinned) !== Boolean(b.isPinned)) return a.isPinned ? -1 : 1;
    if (a.isCustom !== b.isCustom) return a.isCustom ? -1 : 1;
    return a.displayName.localeCompare(b.displayName);
  });
}

export async function discoverAllHostModels(extraEndpoints: DiscoveredProviderEndpoint[] = []): Promise<ModelDescriptor[]> {
  const { customModels, endpoints } = await readCursorCustomSettings();
  const envEndpoint = process.env.CURSOR_REMOTE_CUSTOM_API_BASE;
  const envKey = process.env.CURSOR_REMOTE_CUSTOM_API_KEY;

  const probeTargets: DiscoveredProviderEndpoint[] = [
    ...endpoints,
    ...extraEndpoints,
    ...(envEndpoint ? [{ baseUrl: envEndpoint, apiKey: envKey, label: 'Configured Proxy' }] : []),
    { baseUrl: 'http://127.0.0.1:10100/v1', apiKey: process.env.OPENCODEX_API_KEY, label: 'Local OpenCodex Proxy' },
    { baseUrl: 'http://127.0.0.1:1234/v1', label: 'LM Studio Local' },
  ];

  const uniqueTargets = Array.from(new Map(probeTargets.map((t) => [t.baseUrl, t])).values());
  const probedResults = await Promise.all([
    ...uniqueTargets.map((t) => probeOpenAICompatibleEndpoint(t)),
    probeOllama(),
  ]);

  return deduplicateModels([customModels, ...probedResults, getBuiltinModels()]);
}

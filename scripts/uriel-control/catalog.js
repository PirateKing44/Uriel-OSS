import { randomUUID } from 'node:crypto';
import { z } from 'zod';

import { fail, id } from './common.js';
import { projects, projectById } from './projects.js';

const text = z.string().trim().min(1).max(20_000);
const shortText = z.string().trim().min(1).max(160);
const model = z.string().trim().min(1).max(300);
const role = z.enum(['lead', 'leader', 'teammate']);
const assistantInput = z.object({
  assistant_id: id,
  name: shortText,
  role,
  model,
  thought_level: z.string().trim().min(1).max(64).optional(),
  fast_mode: z.boolean().optional(),
  provider_id: z.string().trim().min(1).max(160).optional(),
}).strict();

const teamInput = z.object({
  name: shortText,
  project_id: id,
  request_id: z.uuid().optional(),
  agents: z.array(assistantInput).min(1).max(8),
}).strict().superRefine((value, ctx) => {
  if (value.agents.filter((agent) => agent.role === 'lead' || agent.role === 'leader').length !== 1) {
    ctx.addIssue({ code: z.ZodIssueCode.custom, message: 'Exactly one team agent must have role lead or leader.' });
  }
});

const pathPart = (value) => encodeURIComponent(value);

function list(value) {
  return Array.isArray(value) ? value : [];
}

function string(value) {
  return typeof value === 'string' ? value : undefined;
}

function parseJson(value) {
  if (typeof value !== 'string') return value;
  try { return JSON.parse(value); } catch { return undefined; }
}

function choices(value) {
  const parsed = parseJson(value);
  const rows = Array.isArray(parsed) ? parsed : list(parsed?.available_models ?? parsed?.available_modes);
  return rows.flatMap((row) => {
    if (typeof row === 'string') return [{ value: row, label: row }];
    const value = string(row?.value) ?? string(row?.id);
    return value ? [{ value, label: string(row.label) ?? string(row.name) ?? value }] : [];
  });
}

function selectOptions(value, category) {
  const options = list(parseJson(value)?.config_options ?? parseJson(value));
  const row = options.find((option) => option && typeof option === 'object' && option.type === 'select' && (option.category === category || (category === 'thought_level' && ['thought_level', 'reasoning_effort'].includes(option.id))));
  if (!row) return [];
  return choices(row.options);
}

function compactAssistant(value) {
  return {
    id: value.id,
    name: value.name,
    description: string(value.description),
    enabled: Boolean(value.enabled),
    agent_id: value.agent_id,
    backend: string(value.agent?.acp_backend) ?? value.agent?.type,
    team_selectable: Boolean(value.team_selectable),
    status: value.agent_status,
  };
}

function compactAgent(agent) {
  const models = selectOptions(agent.config_options, 'model');
  const modes = selectOptions(agent.config_options, 'mode');
  return {
    id: agent.id,
    name: agent.name,
    backend: agent.backend,
    enabled: Boolean(agent.enabled),
    status: agent.status,
    models: models.length ? models : choices(agent.available_models),
    modes: modes.length ? modes : choices(agent.available_modes),
    thought_levels: selectOptions(agent.config_options, 'thought_level'),
  };
}

async function assistants(api) {
  const [rows, agents] = await Promise.all([api('/api/assistants'), api('/api/agents/management')]);
  const byId = new Map(agents.map(agent => [agent.id, compactAgent(agent)]));
  return rows.filter(a => a.enabled).map(row => {
    const agent = byId.get(row.agent_id);
    return { ...compactAssistant(row), models: agent?.models ?? [], thought_levels: agent?.thought_levels ?? [] };
  });
}

async function providers(api) {
  return list(await api('/api/providers')).map(p => ({
    provider_id: p.id, name: p.name,
    models: list(p.models).filter(m => typeof m === 'string' && p.model_enabled?.[m] !== false),
  }));
}

export async function selection(api, args) {
  const choices = await assistants(api);
  return validateSelection(choices, args, false, args.provider_id ? await providers(api) : []);
}

function validateSelection(choices, args, team, providerModels) {
  const assistant = choices.find(a => a.id === args.assistant_id);
  if (!assistant || (team && !assistant.team_selectable))
    fail('Select an enabled, eligible assistant from uriel_list_assistants.');
  if (assistant.backend === 'aionrs') {
    if (!args.provider_id) fail('This assistant requires an explicit provider_id and may use API billing.');
    if (!providerModels.some(p => p.provider_id === args.provider_id && p.models.includes(args.model)))
      fail('Select an enabled model from uriel_list_provider_models.');
  } else {
    if (args.provider_id) fail('Only provider-backed Uriel CLI assistants take provider_id.');
    if (!assistant.models.some(m => m.value === args.model))
      fail('Model unavailable for this assistant. Refresh with uriel_check_agent and check uriel_list_assistants.');
  }
  if (args.thought_level && assistant.thought_levels.length &&
      !assistant.thought_levels.some(t => t.value === args.thought_level)) fail('Unsupported thought_level for this assistant.');
  return assistant;
}

function compactTeam(value) {
  return {
    id: value.id,
    name: value.name,
    created_at: value.created_at,
    updated_at: value.updated_at,
    assistants: list(value.assistants).map((agent) => ({
      slot_id: agent.slot_id,
      name: agent.name,
      role: agent.role,
      conversation_id: agent.conversation_id,
      model: agent.model,
      assistant_id: agent.assistant_id,
      status: agent.status,
      pending_confirmations: agent.pending_confirmations,
    })),
  };
}

/**
 * The intentionally small remote-manager surface.  All mutations call the
 * existing authenticated Uriel API, which retains its normal authorization,
 * confirmation and provider-selection rules.
 */
export function catalog(api) {
  if (typeof api !== 'function') fail('Uriel API client is unavailable.');

  return {
    uriel_list_projects: {
      description: 'List Uriel project areas available to the current account.',
      schema: z.object({}).strict(),
      readOnly: true,
      run: async () => {
        const { entries, truncated } = await projects(api);
        return {
          projects: entries.map(({ chats, ...p }) => ({ ...p, chat_count: chats.length })),
          truncated,
        };
      },
    },
    uriel_list_assistants: {
      description: 'Find enabled assistants and exact models. Use id as assistant_id, models[].value as model. If empty, run uriel_check_agent with agent_id. Provider-backed assistants require explicit provider_id.',
      schema: z.object({}).strict(),
      readOnly: true,
      run: async () => ({ assistants: await assistants(api) }),
    },
    uriel_list_agent_models: {
      description: 'List the models, permission modes and reasoning levels currently advertised by Uriel agents.',
      schema: z.object({}).strict(),
      readOnly: true,
      run: async () => ({
        agents: list(await api('/api/agents/management')).map(compactAgent),
      }),
    },
    uriel_check_agent: {
      description: 'Refresh the model catalog for one agent using agent_id from uriel_list_assistants. May start the agent.',
      schema: z.strictObject({ agent_id: id }),
      readOnly: false,
      run: async ({ agent_id }) => compactAgent(await api('/api/agents/' + pathPart(agent_id) + '/health-check', { method: 'POST' })),
    },
    uriel_list_skills: {
      description: 'List available skill names for skill_ids on uriel_start and uriel_send.',
      schema: z.strictObject({}),
      readOnly: true,
      run: async () => ({ skills: list(await api('/api/skills')).filter(s => !s.missing)
        .map(({ name, source }) => ({ name, source })) }),
    },
    uriel_list_provider_models: {
      description: 'List configured provider IDs and enabled models for provider-backed Uriel CLI only. May incur API charges. Never use as a fallback.',
      schema: z.strictObject({}),
      readOnly: true,
      run: async () => ({ providers: await providers(api) }),
    },
    uriel_list_teams: {
      description: 'List Uriel teams and their members.',
      schema: z.object({}).strict(),
      readOnly: true,
      run: async () => ({ teams: list(await api('/api/teams')).map(compactTeam) }),
    },
    uriel_create_team: {
      description: 'Create a Uriel team using enabled, team-selectable assistants and their advertised models.',
      schema: teamInput,
      readOnly: false,
      async run({ project_id, request_id = randomUUID(), ...input }) {
        input.workspace = (await projectById(api, project_id)).folder;
        const choices = await assistants(api);
        const providerModels = input.agents.some(a => a.provider_id) ? await providers(api) : [];
        for (const member of input.agents) validateSelection(choices, member, true, providerModels);
        const team = await api('/api/teams', { method: 'POST', body: input, key: request_id });
        return { ...compactTeam(team), project_id, request_id };
      },
    },
    uriel_team_status: {
      description: 'Read a team and its current run state.',
      schema: z.object({ team_id: id }).strict(),
      readOnly: true,
      run: async ({ team_id }) => {
        const encoded = pathPart(team_id);
        const [team, run_state] = await Promise.all([
          api(`/api/teams/${encoded}`),
          api(`/api/teams/${encoded}/run-state`),
        ]);
        return { team: compactTeam(team), run_state };
      },
    },
    uriel_team_tasks: {
      description: 'Read the task board for a Uriel team.',
      schema: z.object({ team_id: id }).strict(),
      readOnly: true,
      run: async ({ team_id }) => ({ tasks: list(await api(`/api/teams/${pathPart(team_id)}/tasks`)) }),
    },
    uriel_send_team_message: {
      description: 'Send a bounded text message to a team lead or one named team member. Uriel retains its normal approvals and permission mode.',
      schema: z.object({ team_id: id, content: text, slot_id: id.optional(), request_id: z.uuid().optional() }).strict(),
      readOnly: false,
      run: async ({ team_id, content, slot_id, request_id = randomUUID() }) => {
        const team = pathPart(team_id);
        const target = slot_id ? `/api/teams/${team}/agents/${pathPart(slot_id)}/messages` : `/api/teams/${team}/messages`;
        return api(target, { method: 'POST', body: { content }, key: request_id });
      },
    },
  };
}

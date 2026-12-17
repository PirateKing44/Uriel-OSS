import { createHash } from 'node:crypto';
import { posix } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fail } from './common.js';

// Match the desktop project registry and the native ChatListLayout. A project
// may have no chat (and hence no backend project_id) yet. Its connector ID
// stays stable across the first chat, a sidebar rename and new worktrees.
const settingsPath = '/api/settings/client?keys=workspace.projects,workspace.projectNames,workspace.pinnedProjects,workspace.projectOrder';
const array = value => Array.isArray(value) ? value : [];

function normalize(value) {
  if (typeof value !== 'string') return;
  let path = value.trim();
  if (/^file:\/\//i.test(path)) {
    try { path = fileURLToPath(path, { windows: false }); }
    catch { return; }
  }
  path = path.replace(/\/+$/, '');
  if (path.startsWith('/') && !path.includes('\0')) return path;
}

export function sourceFolder(extra) {
  if (!extra || extra.is_temporary_workspace || extra.custom_workspace === false) return;
  if (extra.workspace_mode === 'worktree')
    return normalize(extra.worktree?.repository_root) ?? normalize(extra.workspace_source_root);
  return normalize(extra.workspace);
}

export function folderId(folder) {
  return folder && 'folder_' + createHash('sha256').update(folder).digest('hex').slice(0, 24);
}

export async function projects(api) {
  const [settings, page] = await Promise.all([api(settingsPath), api('/api/conversations?limit=10000')]);
  const names = new Map(Object.entries(settings['workspace.projectNames'] ?? {})
    .filter(([, name]) => typeof name === 'string' && name.trim())
    .map(([folder, name]) => [normalize(folder), name.trim()]));
  const pins = array(settings['workspace.pinnedProjects']).map(normalize);
  const order = array(settings['workspace.projectOrder']).map(normalize);
  const folders = new Map();
  function add(folder) {
    if (!folder) return;
    if (!folders.has(folder)) folders.set(folder, {
      project_id: folderId(folder), name: names.get(folder) ?? posix.basename(folder),
      folder, pinned: pins.includes(folder), chats: [],
    });
    return folders.get(folder);
  }
  for (const project of array(settings['workspace.projects'])) add(normalize(project?.workspace));
  const chats = page.items.filter(({ extra: e }) => e && !e.is_health_check && !e.team_id && !e.teamId);
  const roots = new Map(chats.filter(c => c.extra.workspace_mode === 'worktree')
    .map(c => [normalize(c.extra.workspace), sourceFolder(c.extra)]));
  for (const chat of chats) {
    let folder = sourceFolder(chat.extra);
    const visited = new Set();
    while (folder && chat.extra.workspace_mode === 'worktree' && roots.has(folder) && !visited.has(folder)) {
      visited.add(folder);
      folder = roots.get(folder);
    }
    add(folder)?.chats.push(chat);
  }
  function rank(p) { return p.pinned ? pins.indexOf(p.folder) : pins.length + order.indexOf(p.folder) + 1; }
  return { entries: [...folders.values()].sort((a, b) => rank(a) - rank(b)), truncated: page.has_more };
}

export async function projectById(api, projectId) {
  const project = (await projects(api)).entries.find(p => p.project_id === projectId);
  if (!project) fail('Project unavailable. Choose a current project_id from uriel_list_projects.');
  return project;
}

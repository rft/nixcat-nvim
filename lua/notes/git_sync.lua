-- Git sync for Obsidian vaults that are git repositories.
--
-- Mirrors what the obsidian-git plugin does in the Obsidian app, so commits
-- from Neovim and from the app look the same:
--   * `git pull --rebase --autostash` the first time a file in the vault is opened
--   * a short while after the last save: commit everything, pull, push
--   * one final commit + pull + push when Neovim exits
--
-- Git never prompts (no password/passphrase dialogs); if the network or SSH
-- key is unavailable the step fails, is reported, and is retried next time.
-- If a pull hits a merge conflict the rebase is aborted, syncing stops for
-- that vault for the rest of the session, and you resolve it by hand.

local M = {}

local sync_delay_ms = 60 * 1000
local EXIT_TIMEOUT_MS = 15 * 1000

local GIT_ENV = {
  GIT_TERMINAL_PROMPT = '0',
  GIT_SSH_COMMAND = 'ssh -o BatchMode=yes -o ConnectTimeout=10',
}

---@class notes.GitSyncRepo
---@field root string
---@field pulled boolean   pulled at least once this session
---@field busy boolean      a git chain is running
---@field rerun boolean     another sync was requested while busy
---@field disabled boolean  stopped after a conflict
---@field timer uv.uv_timer_t?

---@type string[]
local vaults = {}
---@type table<string, notes.GitSyncRepo|false>  keyed by vault path; false = not a git repo
local repos = {}

local function notify(msg, level)
  vim.schedule(function()
    vim.notify('Vault sync: ' .. msg, level or vim.log.levels.INFO, { title = 'Obsidian' })
  end)
end

local function in_dir(path, dir)
  return path == dir or vim.startswith(path, dir .. '/')
end

--- The vault repo a file belongs to, or nil if the file is outside the
--- configured vaults or the vault is not the root of a git repository.
---@param file string
---@return notes.GitSyncRepo?
local function repo_for(file)
  if file == '' then
    return nil
  end
  file = vim.fs.normalize(vim.fn.fnamemodify(file, ':p'))
  for _, vault in ipairs(vaults) do
    if in_dir(file, vault) then
      if repos[vault] == nil then
        local is_repo = vim.uv.fs_stat(vault .. '/.git') ~= nil
        repos[vault] = is_repo and { root = vault, pulled = false, busy = false, rerun = false, disabled = false } or false
      end
      return repos[vault] or nil
    end
  end
  return nil
end

local function rebase_in_progress(root)
  return vim.uv.fs_stat(root .. '/.git/rebase-merge') ~= nil or vim.uv.fs_stat(root .. '/.git/rebase-apply') ~= nil
end

--- Last non-empty line of git's output; that is where it puts the reason.
local function last_line(s)
  local lines = vim.split(vim.trim(s or ''), '\n', { plain = true })
  return lines[#lines] or ''
end

--- Run git steps in order, asynchronously, stopping at the first failure.
--- A step is { args, ok = { extra accepted exit codes } }.
---@param repo notes.GitSyncRepo
---@param steps { [1]: string[], ok?: integer[] }[]
---@param done fun(err: string?, failed_args: string[]?)
local function run_async(repo, steps, done)
  -- vim.system callbacks run inside libuv; finish on the main loop so `done`
  -- may block (rebase --abort) and call the API.
  done = vim.schedule_wrap(done)
  local i = 0
  local function step()
    i = i + 1
    local s = steps[i]
    if not s then
      return done(nil)
    end
    local cmd = vim.list_extend({ 'git', '-C', repo.root }, s[1])
    vim.system(cmd, { text = true, env = GIT_ENV }, function(res)
      if res.code ~= 0 and not vim.list_contains(s.ok or {}, res.code) then
        return done(last_line(res.stderr ~= '' and res.stderr or res.stdout), s[1])
      end
      step()
    end)
  end
  step()
end

local function commit_message()
  return 'vault backup: ' .. os.date '%Y-%m-%d %H:%M:%S' .. ' (nvim)'
end

---@param repo notes.GitSyncRepo
---@param err string
---@param args string[]
local function handle_failure(repo, err, args)
  if args[1] == 'pull' and rebase_in_progress(repo.root) then
    vim.system({ 'git', '-C', repo.root, 'rebase', '--abort' }, { env = GIT_ENV }):wait()
    repo.disabled = true
    notify(
      'merge conflict pulling ' .. repo.root .. '. Auto-sync is off for this session; run `git pull --rebase` there and resolve it by hand.',
      vim.log.levels.ERROR
    )
  else
    notify(('`git %s` failed in %s: %s'):format(args[1], repo.root, err), vim.log.levels.WARN)
  end
end

---@param repo notes.GitSyncRepo
---@param mode 'pull'|'sync'
---@param on_done fun()?
local function start(repo, mode, on_done)
  if repo.disabled then
    return
  end
  if repo.busy then
    repo.rerun = repo.rerun or mode == 'sync'
    return
  end
  repo.busy = true

  local steps
  if mode == 'pull' then
    steps = { { { 'pull', '--rebase', '--autostash' } } }
  else
    steps = {
      { { 'add', '-A' } },
      { { 'commit', '-q', '-m', commit_message() }, ok = { 1 } }, -- 1 = nothing to commit
      { { 'pull', '--rebase', '--autostash' } },
      { { 'push' } },
    }
  end

  run_async(repo, steps, function(err, failed)
    repo.busy = false
    repo.pulled = true
    if err then
      handle_failure(repo, err, failed)
    end
    pcall(vim.cmd.checktime) -- reload buffers whose files the pull changed (fails in the cmdline window)
    if on_done then
      on_done()
    end
    if repo.rerun and not repo.disabled then
      repo.rerun = false
      start(repo, 'sync')
    end
  end)
end

---@param repo notes.GitSyncRepo
local function schedule_sync(repo)
  repo.timer = repo.timer or vim.uv.new_timer()
  repo.timer:stop()
  repo.timer:start(sync_delay_ms, 0, function()
    start(repo, 'sync')
  end)
end

--- Blocking final sync on exit, bounded by EXIT_TIMEOUT_MS in total.
---@param repo notes.GitSyncRepo
local function sync_blocking(repo)
  local deadline = vim.uv.now() + EXIT_TIMEOUT_MS
  local function git(args)
    local left = deadline - vim.uv.now()
    if left <= 0 then
      return { code = -1 }
    end
    local ok, res = pcall(function()
      return vim.system(vim.list_extend({ 'git', '-C', repo.root }, args), { text = true, env = GIT_ENV }):wait(left)
    end)
    return ok and res or { code = -1 }
  end

  git { 'add', '-A' }
  git { 'commit', '-q', '-m', commit_message() } -- exits 1 if nothing to commit
  -- Push only if there is something unpushed (this commit, or one left by a
  -- background sync whose push failed).
  local ahead = git { 'rev-list', '--count', '@{u}..HEAD' }
  if ahead.code == 0 and vim.trim(ahead.stdout or '') == '0' then
    return
  end
  if git({ 'pull', '--rebase', '--autostash' }).code ~= 0 then
    if rebase_in_progress(repo.root) then
      git { 'rebase', '--abort' }
    end
    return -- the commit stays local and is pushed by the next sync
  end
  git { 'push' }
end

--- Sync every vault touched this session right now (bound to a keymap).
function M.sync_now()
  local any = false
  for _, repo in pairs(repos) do
    if repo then
      any = true
      if repo.timer then
        repo.timer:stop()
      end
      repo.disabled = false
      start(repo, 'sync', function()
        if not repo.disabled then
          notify('synced ' .. vim.fn.fnamemodify(repo.root, ':~'))
        end
      end)
    end
  end
  if not any then
    local repo = repo_for(vim.api.nvim_buf_get_name(0))
    if repo then
      return M.sync_now()
    end
    notify('no git vault open', vim.log.levels.WARN)
  end
end

---@param opts { vaults: string[], delay_ms: integer? }
function M.setup(opts)
  sync_delay_ms = opts.delay_ms or sync_delay_ms
  vaults = vim.tbl_map(function(v)
    return vim.fs.normalize(vim.fn.fnamemodify(v, ':p'))
  end, opts.vaults or {})

  local group = vim.api.nvim_create_augroup('notes_git_sync', { clear = true })

  local function on_enter(file)
    local repo = repo_for(file)
    if repo and not repo.pulled then
      repo.pulled = true -- don't start a second pull while the first runs
      start(repo, 'pull')
    end
  end

  vim.api.nvim_create_autocmd('BufEnter', {
    group = group,
    callback = function(ev)
      on_enter(ev.file)
    end,
  })

  vim.api.nvim_create_autocmd('BufWritePost', {
    group = group,
    callback = function(ev)
      local repo = repo_for(ev.file)
      if repo and not repo.disabled then
        schedule_sync(repo)
      end
    end,
  })

  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      for _, repo in pairs(repos) do
        if repo and not repo.disabled then
          if repo.timer then
            repo.timer:stop()
          end
          sync_blocking(repo)
        end
      end
    end,
  })

  -- obsidian.nvim is loaded lazily from a FileType event, so the buffer that
  -- triggered it may already have been entered before these autocmds existed.
  on_enter(vim.api.nvim_buf_get_name(0))
end

return M

local nixcats_utils = require 'nixCatsUtils'

if not nixcats_utils.enableForCategory 'obsidian' then
  return {}
end

local default_vaults = { personal = '~/notes/obsidian/coffeetree' }
local configured_vaults = nixcats_utils.getCatOrDefault({ 'obsidian', 'vaults' }, default_vaults)

local normalized_vaults = {}
for name, location in pairs(configured_vaults) do
  if type(name) == 'string' and name ~= '' and type(location) == 'string' and location ~= '' then
    normalized_vaults[name] = vim.fn.expand(location)
  end
end

if vim.tbl_isempty(normalized_vaults) then
  normalized_vaults = default_vaults
  for key, location in pairs(normalized_vaults) do
    normalized_vaults[key] = vim.fn.expand(location)
  end
end

local default_vault = nixcats_utils.getCatOrDefault({ 'obsidian', 'defaultVault' }, 'personal')
if type(default_vault) ~= 'string' or default_vault == '' or not normalized_vaults[default_vault] then
  default_vault = next(normalized_vaults)
end

local function ensure_vault_dirs()
  for _, location in pairs(normalized_vaults) do
    if vim.fn.isdirectory(location) == 0 then
      vim.fn.mkdir(location, 'p')
    end
  end
end

-- Build workspaces list for obsidian.nvim config
local workspaces = {}
for name, path in pairs(normalized_vaults) do
  table.insert(workspaces, { name = name, path = path })
end

return {
  {
    'obsidian-nvim/obsidian.nvim',
    ft = 'markdown',
    dependencies = {
      'nvim-lua/plenary.nvim',
    },
    cmd = { 'Obsidian' },
    keys = {
      {
        '<leader>mon',
        '<cmd>Obsidian new<cr>',
        desc = '[M]notes [O]bsidian [n]ew note',
      },
      {
        '<leader>moo',
        '<cmd>Obsidian open<cr>',
        desc = '[M]notes [O]bsidian [o]pen in app',
      },
      {
        '<leader>mos',
        '<cmd>Obsidian search<cr>',
        desc = '[M]notes [O]bsidian [s]earch',
      },
      {
        '<leader>moq',
        '<cmd>Obsidian quick_switch<cr>',
        desc = '[M]notes [O]bsidian [q]uick switch',
      },
      {
        '<leader>mob',
        '<cmd>Obsidian backlinks<cr>',
        desc = '[M]notes [O]bsidian [b]acklinks',
      },
      {
        '<leader>mot',
        '<cmd>Obsidian tags<cr>',
        desc = '[M]notes [O]bsidian [t]ags',
      },
      {
        '<leader>mod',
        '<cmd>Obsidian today<cr>',
        desc = '[M]notes [O]bsidian [d]aily note',
      },
      {
        '<leader>moy',
        '<cmd>Obsidian yesterday<cr>',
        desc = '[M]notes [O]bsidian [y]esterday',
      },
      {
        '<leader>mol',
        '<cmd>Obsidian link<cr>',
        mode = 'v',
        desc = '[M]notes [O]bsidian [l]ink selection',
      },
      {
        '<leader>moL',
        '<cmd>Obsidian link_new<cr>',
        mode = 'v',
        desc = '[M]notes [O]bsidian [L]ink new note',
      },
      {
        '<leader>mog',
        function()
          require('notes.git_sync').sync_now()
        end,
        desc = '[M]notes [O]bsidian [g]it sync now',
      },
    },
    -- Completion comes from the plugin's built-in obsidian-ls LSP server, which
    -- nvim-cmp picks up through its nvim_lsp source; no cmp-specific setup needed.
    opts = {
      workspaces = workspaces,
      legacy_commands = false,
      -- Without this, obsidian.nvim auto-picks mini.pick; match the rest of the config.
      picker = {
        name = 'snacks.picker',
      },
      -- Folder names match the Obsidian app's vault layout.
      daily_notes = {
        folder = 'Journal',
        workdays_only = false,
      },
      templates = {
        folder = 'Templates',
      },
      attachments = {
        folder = 'Assets',
      },
      -- Don't write frontmatter on save. Otherwise every saved note gains
      -- `id:`/`aliases: []` (noisy git diffs), and new daily notes open with a
      -- YAML block above the cursor that is easy to type into by mistake.
      -- Existing frontmatter is still read for tags and aliases.
      frontmatter = {
        enabled = false,
      },
      -- Use the title as the filename ("My Note" -> My Note.md) like the Obsidian
      -- app does, instead of the default random zettel ID.
      note_id_func = function(title)
        if title and title ~= '' then
          return title
        end
        return require('obsidian.builtin').zettel_id()
      end,
      -- Disable obsidian UI — markview.nvim already handles markdown rendering
      -- and sets conceallevel=3 which conflicts with obsidian's expectation of 1-2
      ui = {
        enable = false,
      },
      new_notes_location = 'current_dir',
    },
    config = function(_, opts)
      ensure_vault_dirs()
      require('obsidian').setup(opts)
      -- Vaults that are git repos: pull on open, commit/pull/push after saves
      -- and on exit (same as the obsidian-git plugin in the Obsidian app).
      require('notes.git_sync').setup { vaults = vim.tbl_values(normalized_vaults) }
    end,
  },
}

local M = {}
local guard = require('lu5je0.ext.multicursor.guard')

local function reset_hunks(buf, lines, done)
  local async = require('gitsigns.async')
  local cache = require('gitsigns.cache').cache
  local hunks = require('gitsigns.hunks')
  local util = require('gitsigns.util')

  local task = async.run(function()
    local entry = cache[buf]
    if not entry then
      return
    end
    local tick = vim.api.nvim_buf_get_changedtick(buf)
    if not entry:wait_for_hunks(false) then
      return
    end

    -- Signs are debounced. Diff the current buffer against Gitsigns' base.
    local reference = entry.compare_text
    if not reference then
      return
    end
    local changes = entry:get_hunks(true, false, true)
    if not changes or cache[buf] ~= entry or not vim.api.nvim_buf_is_loaded(buf) then
      return
    end
    if tick ~= vim.api.nvim_buf_get_changedtick(buf) or reference ~= entry.compare_text then
      error('Buffer or Git base changed while finding hunks to reset')
    end

    local selected = {}
    local line_count = vim.api.nvim_buf_line_count(buf)
    for _, line in ipairs(lines) do
      local hunk = hunks.find_hunk(line, changes, line_count)
      if hunk then
        selected[hunk] = true
      end
    end
    if not next(selected) then
      vim.api.nvim_echo({ { 'No hunk to reset', 'WarningMsg' } }, false, {})
      return
    end

    local dos = entry:compare_fileformat(reference) == 'dos'
    for i = #changes, 1, -1 do
      local hunk = changes[i]
      if selected[hunk] then
        local first = hunk.type == 'delete' and hunk.added.start or hunk.added.start - 1
        if hunk.removed.no_nl_at_eof ~= hunk.added.no_nl_at_eof then
          local eol = hunk.added.no_nl_at_eof or false
          vim.bo[buf].endofline = eol
          vim.bo[buf].fixendofline = eol
        end
        local replacement = hunk.removed.lines
        if dos then
          replacement = util.strip_cr(replacement, hunk.removed.no_nl_at_eof)
        end
        vim.api.nvim_buf_set_lines(buf, first, first + hunk.added.count, false, replacement)
      end
    end
  end)
  task:await(done)
end

function M.reset_hunk(range)
  local buf = vim.api.nvim_get_current_buf()
  guard.preserve(function(done, lines)
    if lines and not range then
      reset_hunks(buf, lines, done)
    else
      require('gitsigns').reset_hunk(range, nil, done)
    end
  end)
end

function M.reset_buffer()
  guard.preserve(function(done)
    require('gitsigns').reset_buffer()
    done()
  end)
end

return M

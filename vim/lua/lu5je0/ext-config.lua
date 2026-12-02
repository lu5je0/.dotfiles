local loader = require('lu5je0.ext.loader')
local ext_load = loader.ext_load

-- multicursor: Neovim 0.13+ 原生能力（:help multicursor）的按键适配。
ext_load({
  name = 'multicursor',
  config = function()
    require('lu5je0.ext.multicursor').setup()
  end,
})

-- winbar (custom buffer tabs per window)
ext_load({
  name = 'winbar',
  config = function()
    require('lu5je0.ext.winbar')
  end,
})

ext_load({
  name = 'terminal',
  config = function()
    require('lu5je0.ext.terminal').setup()
  end,
  keys = {
    { '<D-i>', mode = { 'n', 'i', 't' } },
    { '<M-i>', mode = { 'n', 'i', 't' } },
    { '<C-}>', mode = { 'n', 'i', 't' }, count = true },
    { '<leader>go', mode = { 'n' } },
  },
  cmd = { 'ToggleTerm', 'TermExec' },
  command_options = { count = 0, nargs = '?' },
  event = { 'TermOpen' },
})

-- clipboard
ext_load({
  name = 'clipboard',
  config = function()
    require('lu5je0.misc.clipboard').setup()
  end,
  event = { 'ExtVeryLazy' },
  keys = {
    { 'p',  mode = { 'n', 'x' } },
    { 'P',  mode = { 'n', 'x' } },
    { 'gp', mode = { 'n', 'x' } },
    { 'gP', mode = { 'n', 'x' } },
  },
})

-- diff_base
ext_load({
  name = 'diff_base',
  config = function()
    require('lu5je0.ext.diff-base').setup()
  end,
  cmd = { 'DiffBase', 'DiffBaseReset' },
})

-- sidebar
ext_load({
  name = 'sidebar',
  config = function()
    require('lu5je0.ext.sidebar').setup()
    require('lu5je0.core.filetree').setup()
  end,
  cmd = { 'Plugins', 'SwapFiles', 'TimeMachine' },
  keys = {
    { mode = { 'n' }, '<leader>e' },
    { mode = { 'n' }, '<leader>E' },
    { mode = { 'n' }, '<leader>fe' },
    { mode = { 'n' }, '<leader>gs' },
    { mode = { 'n' }, '<leader>fb' },
    { mode = { 'n' }, '<leader>fs' },
    { mode = { 'n' }, '<leader>s' },
  },
})

-- ime
ext_load({
  name = 'ime',
  config = function()
    if vim.fn.has('gui') == 0 then
      require('lu5je0.misc.ime').setup()
    end
  end,
  event = { 'InsertEnter', 'CursorHold', 'ExtVeryLazy' },
  keys = {
    { mode = { 'n' }, '<leader>vi' },
  }
})

-- json-helper
ext_load({
  name = 'json-helper',
  config = function()
    require('lu5je0.misc.json-helper').setup()
  end,
  cmd = { 'Json', 'JsonCompress', 'JsonExtract', 'JsonCopyPath', 'JsonFormat', 'JsonSortByKey', 'Jq', 'JsonFixNonStringKey' }
})

-- junkfile
ext_load({
  name = 'junkfile',
  config = function()
    require('lu5je0.misc.junkfile').setup()
  end,
  cmd = { 'JunkFileNew', 'JunkFileSaveAs' }
})

-- formatter
ext_load({
  name = 'formatter',
  config = function()
    local formatter = require('lu5je0.misc.formatter.formatter')
    formatter.setup {
      format_priority = {
        [{ 'javascript' }] = { formatter.FORMAT_TOOL_TYPE.LSP, formatter.FORMAT_TOOL_TYPE.EXTERNAL },
        [{ 'json' }] = { formatter.FORMAT_TOOL_TYPE.EXTERNAL, formatter.FORMAT_TOOL_TYPE.LSP },
        [{ 'bash', 'sh', 'python', 'yaml' }] = { formatter.FORMAT_TOOL_TYPE.EXTERNAL, formatter.FORMAT_TOOL_TYPE.LSP },
      },
      external_formatter = {
        json = {
          format = function()
            vim.cmd [[ JsonFormat ]]
          end,
          range_format = function()
          end,
        },
        sql = {
          format = function()
            vim.cmd(':%!sql-formatter -l mysql')
          end,
          range_format = function()
          end,
        },
        [{ 'bash', 'sh' }] = {
          format = function()
            vim.cmd(':%!shfmt -i ' .. vim.bo.shiftwidth)
          end,
          range_format = function()
          end,
        },
        [{ 'python' }] = {
          format = function()
            vim.cmd(':%!black -q -')
          end,
          range_format = function()
          end,
        },
        html = {
          format = function()
            vim.cmd(':%!prettier --parser html')
          end,
          range_format = function()
            vim.cmd(":'<,'>%!prettier --parser html")
          end,
        },
        [{ 'xml' }] = {
          format = function()
            vim.cmd(':%!xmllint - --format')
          end,
          range_format = function()
          end,
        },
        [{ 'yaml' }] = {
          format = function()
            vim.cmd(':%!prettier --parser yaml')
          end,
          range_format = function()
            vim.cmd(":'<,'>%!prettier --parser yaml")
          end,
        },
        [{ 'markdown' }] = {
          format = function()
            vim.cmd(':%!prettier --parser markdown')
          end,
          range_format = function()
            vim.cmd(":'<,'>%!prettier --parser markdown")
          end,
        },
        [{ 'javascript' }] = {
          format = function()
            vim.cmd(':%!prettier --parser babel')
          end,
          range_format = function()
            vim.cmd(":'<,'>%!prettier --parser babel")
          end,
        }
      }
    }
  end,
  keys = {
    { mode = { 'n', 'x' }, '<leader>cf' },
    { mode = { 'n', 'x' }, '<leader>cF' },
  },
})

-- var-naming-converter
ext_load({
  name = 'var-naming-converter',
  config = function()
    require('lu5je0.misc.var-naming-converter').key_mapping()
  end,
  keys = {
    { mode = { 'x', 'n' }, '<leader>cn' },
  },
})

-- code-runner
ext_load({
  name = 'code-runner',
  config = function()
    require('lu5je0.misc.code-runner').key_mapping()
    require('lu5je0.misc.code-runner').create_command()
  end,
  keys = {
    { mode = { 'n' }, '<leader>rr' },
    { mode = { 'n' }, '<leader>rd' },
  },
  cmd = { 'LuaDevOn', 'LuaDevOff' }
})

-- quit-prompt
ext_load({
  name = 'quit-prompt',
  config = function()
    require('lu5je0.misc.quit-prompt').setup()
  end,
  keys = {
    { mode = { 'n' }, '<leader>q' },
    { mode = { 'n' }, '<leader>Q' },
  }
})

ext_load({
  name = 'redir',
  config = function()
    require('lu5je0.misc.redir')
  end,
  cmd = { 'Redir' },
  complete = true,
})

ext_load({
  name = 'base64',
  config = function()
    require('lu5je0.misc.base64').create_command()
  end,
  cmd = { 'Base64Decode', 'Base64Encode' }
})

ext_load({
  name = 'gmt',
  config = function()
    require('lu5je0.misc.gmt').create_command()
  end,
  cmd = { 'TimestampToggle' }
})

ext_load({
  name = 'timestamp',
  config = function()
    require('lu5je0.misc.timestamp').setup()
  end,
  cmd = { 'TimestampModify', 'TimestampShow', 'TimestampReplaceAll' }
})

ext_load({
  name = 'set-operation',
  config = function()
    require('lu5je0.misc.set-operation').setup()
  end,
  cmd = { 'SetOperation' }
})

ext_load({
  name = 'line-tools',
  config = function()
    require('lu5je0.misc.line-tools').setup()
  end,
  cmd = { 'KeepLines', 'DelLines', 'KeepMatchs' }
})

ext_load({
  name = 'comment',
  config = function()
    require('lu5je0.core.comment').setup()
  end,
  keys = {
    { mode = { 'x' }, 'gc' },
  }
})

ext_load({
  name = 'calculator',
  config = function()
    require('lu5je0.misc.calculator').setup()
  end,
  keys = {
    { mode = { 'n' }, '<leader>a' },
    { mode = { 'x' }, '<leader>a' },
  }
})

ext_load({
  name = 'translator',
  config = function()
    require('lu5je0.misc.translator').setup({
      width = 50
    })
  end,
  keys = {
    { mode = { 'n', 'x' }, '<leader>ww' },
    { mode = { 'n', 'x' }, '<leader>wr' },
  }
})

ext_load({
  name = 'boole',
  config = function()
    require('lu5je0.ext.boole').setup({
      mappings = {},
      -- User defined loops
      additions = {
        -- { 'Foo', 'Bar' },
      },
      allow_caps_additions = {
        -- enable -> disable
        -- Enable -> Disable
        -- ENABLE -> DISABLE
        { 'enable', 'disable' },
      },
    })
  end,
  keys = {
    { mode = { 'n' }, '<c-a>' },
    { mode = { 'n' }, '<c-x>' },
  }
})

ext_load({
  name = 'git',
  config = function()
    require('lu5je0.ext.git').setup({
      log_width = 30,
      win_height = 0.5,
      win_height_expanded = 0.9,
      project_log = {
        max_commits = 1000,
      },
      line_log = {},
      git_status = {}
    })
  end,
  keys = {
    { mode = { 'x' }, '<leader>gl' },
    { mode = { 'n' }, '<leader>gl' },
    { mode = { 'n' }, '<leader>gL' },
    -- { mode = { 'n' }, '<leader>gs' },
    { mode = { 'n' }, '<leader>gb' },
  },
  cmd = { 'GitStatusLog' }
})

-- lazy_load({
--   config = function()
--     require('lu5je0.ext.plugins_helper').load_plugin('nvim-ufo')
--   end,
--   keys = {
--     { mode = { 'n' }, 'zc' },
--     { mode = { 'n' }, 'zo' },
--     { mode = { 'n' }, 'zM' },
--     { mode = { 'n' }, 'zR' },
--     { mode = { 'n' }, 'zl' },
--     defer = 60,
--   },
--   event = { 'CursorHold' }
-- })

-- snippets
-- require('lu5je0.core.snippets').setup()

ext_load({
  name = 'statusline',
  config = function()
    require('lu5je0.ext.statusline').setup()
  end,
})

-- require('lu5je0.misc.dirbuf-hijack').setup()
-- ext_load({
--   name = 'oil-hijack',
--   config = function()
--     require('lu5je0.misc.oil-hijack').setup()
--   end,
-- })
ext_load({
  name = 'fs-edit-hijack',
  config = function()
    local group = vim.api.nvim_create_augroup('fs-edit-hijack', { clear = true })
    vim.api.nvim_create_autocmd('BufEnter', {
      group = group,
      pattern = '*',
      callback = function(ev)
        if ev.file == '' then return end
        if vim.fn.isdirectory(ev.file) == 0 then return end
        vim.api.nvim_del_augroup_by_id(group)
        vim.defer_fn(function()
          require('lu5je0.ext.sidebar.sources.files.fs-edit').open_dir(ev.file)
        end, 0)
      end,
    })
  end,
})


ext_load({
  name = 'time-machine',
  config = function()
    require('lu5je0.misc.time-machine').setup()
  end,
  event = { 'ExtVeryLazy' },
})

-- patch
ext_load({
  name = 'fix-untitled-buffer-diagnostic',
  config = function()
    require('lu5je0.patch.fix-untitled-buffer-diagnostic')
  end,
  event = { 'ExtVeryLazy' },
})

return loader

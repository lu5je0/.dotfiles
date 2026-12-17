local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')
vim.opt.rtp:prepend(root)
vim.env.XDG_STATE_HOME = vim.fn.tempname()

require('lu5je0.patch.fix-untitled-buffer-diagnostic')

local first = vim.api.nvim_get_current_buf()
vim.bo.filetype = 'json'
vim.api.nvim_buf_set_lines(first, 0, -1, false, { '{"x": }' })
local uri = vim.lsp.util.make_text_document_params(0).uri
local second = vim.api.nvim_create_buf(true, false)
vim.api.nvim_set_current_buf(second)
vim.bo.filetype = 'json'
assert(uri ~= vim.lsp.util.make_text_document_params(0).uri, 'untitled buffers must have distinct LSP URIs')
assert(uri == vim.uri.from_buf(first), 'buffer 0 must resolve to the actual buffer number')
assert(uri == vim.uri_from_bufnr(first), 'legacy callers must use the same URI')

local function publish(diagnostics)
  vim.lsp.diagnostic.on_publish_diagnostics(nil, { uri = uri, diagnostics = diagnostics }, { client_id = 1 })
end

publish {
  {
    message = 'Value expected',
    severity = vim.diagnostic.severity.ERROR,
    range = { start = { line = 0, character = 6 }, ['end'] = { line = 0, character = 7 } },
  },
}
assert(#vim.diagnostic.get(first) == 1, 'diagnostic missing from the source buffer')
assert(#vim.diagnostic.get(second) == 0, 'diagnostic leaked to the current buffer')
publish {}
assert(#vim.diagnostic.get(first) == 0, 'empty diagnostics must clear the previous error')

local path = vim.fn.tempname() .. '.json'
vim.api.nvim_buf_set_name(first, path)
assert(vim.uri.from_buf(first) == vim.uri.from_fname(path), 'named buffers must use the real file URI')
assert(vim.fn.bufexists(vim.uri.to_fname(uri)) == 0, 'previous URI must stop matching after rename')

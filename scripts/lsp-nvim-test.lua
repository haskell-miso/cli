-- Run in a headless Neovim that has app/Main.hs of a new project (the
-- counter template) open, by scripts/lsp-nvim-test.sh: what the editor gets
-- from miso lsp.
local function main()
  local buf = vim.api.nvim_get_current_buf()
  local function check(ok, msg, got)
    if not ok then
      error(msg .. (got ~= nil and ': ' .. vim.inspect(got) or ''), 0)
    end
    print('ok: ' .. msg .. '\n')
  end
  local function client()
    return vim.lsp.get_clients({ bufnr = buf, name = 'miso' })[1]
  end
  check(vim.wait(20000, function() return client() ~= nil and client().initialized end, 50), 'miso lsp starts for a Haskell file')

  -- a request at the first place of a text, which a server answers after it
  -- has checked the file
  local function request(method, text, after)
    for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
      local s, e = line:find(text, 1, true)
      if s then
        local r = client():request_sync('textDocument/' .. method, {
          textDocument = { uri = vim.uri_from_bufnr(buf) },
          position = { line = i - 1, character = after and e or s - 1 },
        }, 120000, buf)
        return r and r.result
      end
    end
    error('no ' .. text .. ' in the file', 0)
  end
  local function problems()
    return vim.tbl_map(function(d) return (d.lnum + 1) .. ': ' .. d.message end, vim.diagnostic.get(buf))
  end

  local hover = request('hover', 'component 0')
  check(#problems() == 0, 'no errors in a new project', problems())
  local text = type(hover) == 'table' and hover.contents.value or ''
  check(text:find('component ::', 1, true) and text:find('Miso', 1, true), 'hover on component of miso has its type', hover)
  local def = request('definition', 'update_ view_')
  check(type(def) == 'table' and def.range and vim.api.nvim_buf_get_lines(buf, def.range.start.line, def.range.start.line + 1, false)[1]:find('^update_'), 'go to definition of update_', def)
  local items = request('completion', 'startA', true)
  local labels = vim.tbl_map(function(i) return i.label end, type(items) == 'table' and items.items or {})
  check(vim.tbl_contains(labels, 'startApp'), 'completion of startA has startApp', labels)

  local n = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_buf_set_lines(buf, n, n, false, { '', 'oops :: Int', 'oops = "not an int"' })
  vim.cmd('silent write')
  vim.wait(60000, function() return #problems() > 0 end, 50)
  local ds = vim.diagnostic.get(buf)
  check(#ds == 1 and ds[1].lnum == n + 2, 'a type error is shown at its line, on save', problems())
  vim.api.nvim_buf_set_lines(buf, n, -1, false, {})
  vim.cmd('silent write')
  check(vim.wait(60000, function() return #problems() == 0 end, 50), 'and is gone when it is fixed', problems())
end

local ok, err = pcall(main)
if not ok then
  io.stderr:write('\nlsp-nvim test: ' .. tostring(err) .. '\n')
  vim.cmd('cquit 1')
end
vim.cmd('qall!')

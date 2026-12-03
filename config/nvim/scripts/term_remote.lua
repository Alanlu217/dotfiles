-- Wrapper behind the `nvim` shim that core.terminal puts first on PATH.
-- Run as: nvim -l scripts/term_remote.lua <args...>
--
-- Inside a Neovim terminal ($NVIM is set) `nvim file` asks the parent Neovim
-- to open the file instead of starting a nested editor. Anything else (no
-- $NVIM, no file arguments, option flags, an unreachable server) runs the real
-- nvim unchanged, so the wrapper never makes plain `nvim` worse.
--
--   nvim a.txt b.txt   open in the parent (first file shown, the rest listed)
--   nvim +42 a.txt     ... and jump to line 42
--   nvim --wait a.txt  block until the buffer is closed (git commit messages
--                      and similar are detected and waited on automatically)

local uv = vim.uv or vim.loop
local FOREVER = 2 ^ 31 - 1

local argv = {}
for i = 1, #arg do
  argv[i] = arg[i]
end

local function passthrough()
  local done, code = false, 0
  local handle, err = uv.spawn(vim.v.progpath, { args = argv, stdio = { 0, 1, 2 } }, function(c)
    code, done = c, true
  end)
  if not handle then
    io.stderr:write("nvim: could not start: " .. tostring(err) .. "\n")
    os.exit(1)
  end
  vim.wait(FOREVER, function()
    return done
  end, 20)
  os.exit(code)
end

local addr = vim.env.NVIM
if not addr or addr == "" or #argv == 0 then
  return passthrough()
end

local paths, line, wait = {}, nil, false
for _, a in ipairs(argv) do
  if a == "--wait" then
    wait = true
  elseif a:match("^%+%d+$") and #paths == 0 then
    line = tonumber(a:sub(2))
  elseif a:sub(1, 1) == "-" or a:sub(1, 1) == "+" then
    return passthrough() -- a real nvim flag or +cmd: not ours to interpret
  else
    paths[#paths + 1] = vim.fn.fnamemodify(a, ":p")
  end
end
if #paths == 0 then
  return passthrough()
end

-- Editors started by git (and friends) must block until the message is saved.
local base = vim.fs.basename(paths[1])
if base:find("EDITMSG$") or base == "MERGE_MSG" or base == "SQUASH_MSG" or base == "git-rebase-todo" then
  wait = true
end

local ok, chan = pcall(vim.fn.sockconnect, "pipe", addr, { rpc = true })
if not ok or chan == 0 then
  return passthrough()
end

local sent, buf = pcall(
  vim.rpcrequest,
  chan,
  "nvim_exec_lua",
  'return require("core.terminal").edit(...)',
  { paths, { line = line, wait = wait } }
)
if not sent then
  return passthrough() -- parent has no core.terminal (different config): fall back
end

if wait and type(buf) == "number" then
  vim.wait(FOREVER, function()
    local alive, valid = pcall(vim.rpcrequest, chan, "nvim_buf_is_valid", buf)
    return not alive or not valid
  end, 200)
end
os.exit(0)

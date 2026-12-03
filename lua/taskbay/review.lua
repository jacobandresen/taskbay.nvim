-- The changed-files picker of a task (or of the current repository): a diff preview of
-- each file, scoped to the working changes or everything since the recorded base.
local M = {}
local core = require("taskbay.core")
local tasks = require("taskbay.store")

local STATUS_HL = { A = "DiagnosticOk", ["?"] = "DiagnosticOk", D = "DiagnosticError" }

local function format_row(item)
  local status, tag, path = item.text:match("^(%S+) (%[%S+%]) (.+)$")
  return {
    { status .. " ", STATUS_HL[status:sub(1, 1)] or "DiagnosticWarn" },
    { tag .. " ", "Comment" },
    { path },
  }
end

local function layout()
  return {
    layout = {
      box = "horizontal",
      width = 0,
      height = 0.9,
      { win = "preview", title = "{preview}", border = true,
        footer = " Enter open  C-g working/base  C-r refresh ", footer_pos = "center" },
      {
        box = "vertical",
        width = vim.o.columns < 90 and 0.25 or 0.3,
        border = true,
        title = "{title}",
        { win = "input", height = 1, border = "bottom" },
        { win = "list", border = "none" },
      },
    },
  }
end

function M.preview(ctx)
  local item = ctx.item
  ctx.preview:reset()
  if not item then return end
  ctx.preview:set_title(" " .. core.clean(item.file) .. " ")
  -- Git's whole output is held in memory: a huge file (a log an agent wrote) would stall the editor.
  local stat = vim.uv.fs_stat(item.cwd .. "/" .. item.file)
  if stat and stat.size > 5 * 1024 * 1024 then
    return ctx.preview:set_lines({ ("%s is %.1f MB; open it to inspect it."):format(
      core.clean(item.file), stat.size / 1024 / 1024) })
  end
  ctx.preview:set_lines({ "Loading diff..." })
  core.task(function()
    local argv = { "git", "--literal-pathspecs", "--no-pager", "diff", "--no-color", "--no-ext-diff", "--no-textconv" }
    if item.untracked then
      vim.list_extend(argv, { "--no-index", "--", "/dev/null", item.file })
    else
      if item.staged then argv[#argv + 1] = "--cached" end
      if item.base then argv[#argv + 1] = item.base end
      argv[#argv + 1] = "--"
      if item.old then argv[#argv + 1] = item.old end
      argv[#argv + 1] = item.file
    end
    local result = core.run(argv, item.cwd, true)
    if ctx.picker.closed or ctx.picker:current() ~= item or not ctx.preview.win:valid() then return end
    if result.code ~= 0 and not (item.untracked and result.code == 1) then
      ctx.preview:set_lines({ "Diff failed:", core.clean(result.stderr) })
      return
    end
    local lines = vim.split(result.stdout, "\n", { plain = true })
    if #lines > 10000 then
      lines = vim.list_slice(lines, 1, 10000)
      table.insert(lines, 1, "Preview truncated to 10,000 lines; open the file to inspect all content.")
    end
    if result.stdout == "" then lines = { "No textual diff (the file may have changed since refresh)." } end
    ctx.preview:set_lines(lines)
    ctx.preview:highlight({ ft = "diff" })
  end)
end

function M.review(workspace, scope)
  local path = workspace and workspace.path or core.root()
  local selected_scope = scope or "working"
  core.task(function()
    if workspace then
      core.validate(workspace)
    else
      -- Git names changes from the top of the repository, which the root (LazyVim's, in a
      -- monorepo) can sit below: list, preview and open them all from there.
      path = core.real(vim.trim(core.git(path, "rev-parse", "--show-toplevel")))
    end
    local rows = core.files(workspace or { path = path }, selected_scope)
    if #rows == 0 and workspace and not scope then
      rows = core.files(workspace, "issue")
      if #rows > 0 then selected_scope = "issue" end
    end
    if #rows == 0 then
      core.notify("No " .. selected_scope .. " changes", vim.log.levels.INFO)
      return
    end
    Snacks.picker({
      title = (" %s changes (%d)%s "):format(
        selected_scope, #rows, workspace and (" · " .. tasks.label(workspace)) or ""),
      cwd = path,
      items = rows,
      format = format_row,
      preview = M.preview,
      layout = layout(),
      previewers = { diff = { style = "syntax" } },
      confirm = function(picker, item)
        if not item then return end
        if item.status and item.status:sub(1, 1) == "D" then
          core.notify("Deleted file; inspect its diff in the preview", vim.log.levels.INFO)
          return
        end
        picker:close()
        if workspace then core.open(workspace) end
        -- The agent's window is pinned to its terminal: open the file beside it instead.
        if vim.wo.winfixbuf or vim.bo.buftype == "terminal" then vim.cmd("botright vsplit") end
        -- magic.file = false: the name is taken literally (no backtick shell commands, no %, # or $VAR).
        vim.api.nvim_cmd({ cmd = "edit", args = { path .. "/" .. item.file }, magic = { file = false } }, {})
      end,
      actions = {
        issue_scope = function(picker)
          picker:close()
          if not workspace then return core.notify("Base comparison requires a task workspace", vim.log.levels.WARN) end
          M.review(workspace, selected_scope == "working" and "issue" or "working")
        end,
        refresh_issue = function(picker)
          picker:close()
          M.review(workspace, selected_scope)
        end,
      },
      win = {
        input = {
          keys = {
            ["<C-g>"] = { "issue_scope", mode = { "i", "n" }, desc = "Working / Recorded Base Changes" },
            ["<C-r>"] = { "refresh_issue", mode = { "i", "n" }, desc = "Refresh Diff" },
          },
        },
      },
    })
  end)
end

return M

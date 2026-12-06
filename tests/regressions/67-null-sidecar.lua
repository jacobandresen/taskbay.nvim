-- #67: JSON null in a task's metadata (hand edits, sidecars of old GitHub imports) reads as a
-- missing value instead of breaking Fields and the task buffer.
local T = dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h") .. "/lib.lua")({ name = "regression-67" })
local tasks, fields = require("taskbay.store"), require("taskbay.fields")
local repository = T.create_repository("repo")

local function fields_of(json)
  local target = vim.tbl_extend("force", tasks.create(repository, "Imported"), { task_root = repository.root })
  vim.fn.writefile({ json }, tasks.meta_path(target))
  return fields.fields(target)
end

T.case("null details fall back to the issue snapshot", function()
  local result = fields_of('{"origin":"github.com/o/r#5","details":null,"issue":{"author":{"login":"kim"}}}')
  assert(result.readonly.author == "kim" and result.readonly.origin == "github.com/o/r#5", vim.inspect(result.readonly))
end)

T.case("null values in an old GitHub snapshot are missing values", function()
  local result = fields_of('{"issue":{"title":null,"body":null,"state":null,"milestone":null,"author":null,'
    .. '"labels":null,"assignees":null,"comments":null,"createdAt":null}}')
  assert(result.readonly.author == nil and result.readonly.comments == nil and result.readonly.created_at == nil,
    vim.inspect(result.readonly))
  local issue = tasks.remote("github").normalise(vim.json.decode('{"milestone":null,"labels":null,"state":null}'))
  assert(issue.milestone == nil and #issue.labels == 0 and issue.state == "open", vim.inspect(issue))
end)

T.done("regression #67: null metadata values do not break Fields")

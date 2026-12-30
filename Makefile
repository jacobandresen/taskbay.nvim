# The plugin and its tests are written in Fennel. Neovim loads the plugin compiled, from lua/; the
# compiled tests go to .build/, which mirrors the repository. Git ignores both.
NVIM ?= nvim
HEADLESS := $(NVIM) --headless -u NONE -i NONE -l

# Tested with Fennel 1.6.1. FENNEL names another command, e.g. FENNEL="luajit path/to/fennel".
FENNEL ?= fennel

# The modules of wei that :TaskbayPlan runs (see fnl/taskbay/plan.fnl), at a commit it is
# tested with. Git fetches it to .build/ once.
WEI_URL := https://github.com/aklt/wei
WEI_COMMIT := 076eafc4dfa667022656884888be870d3617a3127dbfa03f685eeb5dd65e4fce
WEI_SOURCE := .build/wei-$(WEI_COMMIT)
WEI := $(patsubst %,lua/taskbay/wei/%.lua,api clone commands datetime key text)

LUA := $(patsubst fnl/%.fnl,lua/%.lua,$(shell find fnl -name '*.fnl')) $(WEI)
TESTS := $(patsubst %.fnl,.build/%.lua,$(shell find tests -name '*.fnl'))
# What the compiled tests find next to them: the plugin, the pi extension and the other fixtures.
LINKS := $(addprefix .build/,lua agents plugin $(wildcard tests/*.py tests/fixtures/*.py tests/fixtures/*.ts))
STALE := $(filter-out $(LUA) $(TESTS),$(shell find lua .build/tests -name '*.lua' 2>/dev/null))

# --correlate keeps Lua line numbers equal to the Fennel ones: errors and coverage name source lines.
COMPILE := $(FENNEL) --globals vim,LazyVim,jit,arg,unpack,setfenv --correlate --compile

.PHONY: plugin build compiler test coverage test-live-ollama test-live-cube test-live-projects
.DELETE_ON_ERROR: # an interrupted fetch is not a finished one

plugin: $(LUA)
	@rm -f $(STALE)
	@touch lua/.compiled # plugin/taskbay.vim compares the sources with it

build: plugin $(TESTS) $(LINKS)

$(LUA) $(TESTS): | compiler

compiler:
	@command -v $(firstword $(FENNEL)) >/dev/null || \
		{ echo "taskbay.nvim needs the Fennel compiler: install fennel (https://fennel-lang.org/setup)" >&2; exit 1; }

lua/%.lua: fnl/%.fnl Makefile
	@mkdir -p $(dir $@)
	@echo $<
	@{ printf '%s' '-- Generated from $<; do not edit. '; $(COMPILE) $<; } > $@.$$$$ && mv $@.$$$$ $@ || { rm -f $@.$$$$; exit 1; }

$(WEI_SOURCE)/.git/FETCH_HEAD:
	@git init -q --object-format=sha256 $(WEI_SOURCE)
	git -C $(WEI_SOURCE) fetch -q --depth 1 $(WEI_URL) $(WEI_COMMIT)
	@git -C $(WEI_SOURCE) checkout -q FETCH_HEAD

$(WEI): lua/taskbay/wei/%.lua: $(WEI_SOURCE)/.git/FETCH_HEAD Makefile
	@mkdir -p $(dir $@)
	@echo wei: src/$*.fnl
	@$(COMPILE) $(WEI_SOURCE)/src/$*.fnl > $@.$$$$ && mv $@.$$$$ $@ || { rm -f $@.$$$$; exit 1; }

.build/tests/%.lua: tests/%.fnl Makefile
	@mkdir -p $(dir $@)
	@echo $<
	@$(COMPILE) $< > $@.$$$$ && mv $@.$$$$ $@ || { rm -f $@.$$$$; exit 1; }

$(LINKS):
	@mkdir -p $(dir $@)
	@ln -sfn $(CURDIR)/$(@:.build/%=%) $@

# All tests, or the ones named: make test T="core regressions/task-click"
test: build
	$(HEADLESS) .build/tests/run.lua $(T)

coverage: build
	$(HEADLESS) .build/tests/coverage.lua

# On-demand multi-language :TaskbayLive Fennel suite against local Ollama (never runs in CI).
test-live-ollama: build
	$(HEADLESS) .build/tests/live_ollama/run.lua $(T)

# On-demand C + SDL2 spinning 3D cube generation & visual verification against local Ollama (never runs in CI).
test-live-cube: build
	$(HEADLESS) .build/tests/live_ollama/cube_demo.lua

# On-demand 10 from-scratch multi-language projects via Taskbay + local Ollama (never runs in CI).
test-live-projects: build
	$(HEADLESS) .build/tests/live_ollama/projects_run.lua $(T)

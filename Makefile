HERDR ?= herdr
HERDR_CONFIG_DIR ?= $(HOME)/.config/herdr
REX ?= rex
REX_CONFIG_DIR ?= $(HOME)/.config/rex

.PHONY: all test test-rex install-lf-preview bootstrap-herdr install-herdr-config install-herdr-plugins install-rex-config

all: install-lf-preview test

install-lf-preview:
	cargo install --locked --git https://github.com/unphased/kitty-preview kitty-preview

test:
	bash -n bat-lf-previewer
	sh -n lf-kitty-cleaner
	perl -c sony-arw-preview
	python3 test-sony-arw-preview.py
	python3 test-lf-previewer.py
	python3 test-ghostty-quickdash-ssh-active.py
	python3 test-ssh-server-security-check.py
	zsh -n zprofile
	@if command -v "$(REX)" >/dev/null 2>&1; then REX_CONFIG="$(CURDIR)/rex-init.lua" "$(REX)" config check >/dev/null; else echo "skipping rex config check: $(REX) not found"; fi
	zsh -n zshrc zsh/herdr-machine-background.zsh nvim/shell/nvim-bgcolor.zsh test-git-cli-helpers.zsh test-git-log-args.zsh test-herdr-machine-background.zsh test-nvim-bgcolor-hook.zsh
	sh -n herdr-focus.sh herdr-resize.sh herdr-sidebar-resize.sh herdr-session-context.sh ssh-server-security-check.sh ghostty-quickdash.sh ghostty-quickdash-ssh-log.sh ghostty-quickdash-ssh-active.sh herdr-plugins/copy-pane-id/move-pane-new-workspace.sh herdr-plugins/move-pane-new-tab/move-pane-new-tab.sh
	sh -n linux-vt-install.sh linux-vt-startup.sh linux-vt-font-select.sh test-linux-vt.sh
	bash -n test-herdr-sidebar-resize.sh git-lg-full.sh test-git-lg-full.sh test-herdr-copy-pane-id-plugin.sh test-herdr-focus.sh test-herdr-resize.sh test-herdr-pane-navigator.sh test-herdr-move-pane-new-tab-plugin.sh test-herdr-plugin-install.sh test-herdr-session-context.sh herdr-plugins/install.sh
	./test-linux-vt.sh
	zsh test-herdr-machine-background.zsh
	zsh test-nvim-bgcolor-hook.zsh
	zsh test-git-cli-helpers.zsh
	zsh test-git-log-args.zsh
	python3 test-zsh-alt-arrows.py
	./test-git-lg-full.sh
	./test-herdr-copy-pane-id-plugin.sh
	sh -n herdr-plugins/capture-command.sh herdr-plugins/reveal-location/open-editor.sh
	python3 test-herdr-capture-command.py
	python3 test-herdr-pane-recording.py
	python3 test-herdr-open-history.py
	./test-herdr-focus.sh
	python3 test-herdr-focus-concurrency.py
	./test-herdr-resize.sh
	./test-herdr-sidebar-resize.sh
	./test-herdr-pane-navigator.sh
	./test-herdr-move-pane-new-tab-plugin.sh
	./test-herdr-plugin-install.sh
	./test-herdr-session-context.sh
	sh test-herdr-reveal-location.sh
	sh test-nvim-reveal.sh
	$(MAKE) -C herdr-plugins/pane-navigator test
	$(MAKE) -C herdr-plugins/pane-load test

bootstrap-herdr: install-herdr-plugins

install-herdr-config:
	@mkdir -p "$(HERDR_CONFIG_DIR)"
	@if [ ! -e "$(HERDR_CONFIG_DIR)/config.toml" ] && [ ! -L "$(HERDR_CONFIG_DIR)/config.toml" ]; then \
		ln -s "$(CURDIR)/herdr.toml" "$(HERDR_CONFIG_DIR)/config.toml"; \
	else \
		echo "keeping existing $(HERDR_CONFIG_DIR)/config.toml"; \
	fi

install-herdr-plugins: install-herdr-config
	HERDR="$(HERDR)" ./herdr-plugins/install.sh

install-rex-config:
	@mkdir -p "$(REX_CONFIG_DIR)"
	@if [ ! -e "$(REX_CONFIG_DIR)/init.lua" ] && [ ! -L "$(REX_CONFIG_DIR)/init.lua" ]; then \
		ln -s "$(CURDIR)/rex-init.lua" "$(REX_CONFIG_DIR)/init.lua"; \
	else \
		echo "keeping existing $(REX_CONFIG_DIR)/init.lua"; \
	fi

# Needs a running Rex server; works in a throwaway session it kills after.
test-rex:
	lua test-rex-edge-nav.lua
	./test-rex-edge-nav-e2e.sh
	./test-rex-pane-yank.sh
	./test-rex-nav-history.sh
	./test-rex-split-cwd.sh
	./test-rex-send-key.sh
	@if [ -n "$(ROOTPLEX)" ]; then ./test-rex-on-rootplex.sh "$(ROOTPLEX)"; else echo "skipping rootplex: set ROOTPLEX=path/to/rootplex"; fi

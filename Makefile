NVIM ?= nvim
STYLUA ?= stylua
REFINE_PROTOCOL_ROOT ?= ../refine-protocol
PROTOCOL_SCENARIOS := base-handshake golden-writing-session typed-rejections fatal-fault reconnect-resumed reconnect-lost-state sequence-exhaustion invalid-server-inputs markdown-hard-line-breaks suggestion-shortcuts modifier-gestures

.PHONY: check format format-check helptags helptags-check test test-conformance test-core test-health test-nvim

check: format-check test helptags-check

format:
	$(STYLUA) .

format-check:
	$(STYLUA) --check .

helptags:
	$(NVIM) --clean --headless -u NONE -c "helptags doc" -c qa

helptags-check: helptags
	git diff --exit-code -- doc/tags

test: test-core test-nvim test-health

test-core:
	$(NVIM) --clean --headless -u NONE -l tests/core/run.lua

test-health:
	$(NVIM) --clean --headless -u NONE -l tests/health/run.lua

test-nvim:
	@set -e; for spec in tests/nvim/*_spec.lua; do \
		echo "==> $$spec"; \
		$(NVIM) --clean --headless -u NONE -l "$$spec"; \
	done

test-conformance:
	$(NVIM) --clean --headless -u NONE -l tests/conformance/focus.lua "$(REFINE_PROTOCOL_ROOT)/vectors/editor-focus/messages.json"
	@set -e; for scenario in $(PROTOCOL_SCENARIOS); do \
		python3 "$(REFINE_PROTOCOL_ROOT)/runner/conformance.py" socket \
			--scenario "$$scenario" \
			--client "$(NVIM)" --clean --headless -u NONE \
			-l "$(CURDIR)/tests/conformance/run.lua"; \
	done

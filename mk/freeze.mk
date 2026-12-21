# make freeze: sha256 of every file under FREEZE_DIRS into FREEZE_FILE (moved here from pd/mk on 2026-12-16)
# make check-freeze: what changed since, exit 1 if anything did
# a project sets FREEZE_DIRS, then includes this
$(if $(FREEZE_DIRS),,$(error FREEZE_DIRS is empty))
FREEZE_FILE ?= FREEZE.sha256
FROZEN = $(sort $(shell find $(FREEZE_DIRS) -type f -not -path '*/__pycache__/*'))

.PHONY: freeze check-freeze
freeze:
	@sha256sum $(FROZEN) > $(FREEZE_FILE)
	@echo "froze $(words $(FROZEN)) files under $(FREEZE_DIRS)"

check-freeze:
	@d=$$(sha256sum $(FROZEN) | diff $(FREEZE_FILE) -) \
		|| { echo "changed since make freeze (< frozen, > now):"; echo "$$d" | grep '^[<>]'; exit 1; }

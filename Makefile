.PHONY: test lint fmt fmt-check pre-commit package verify-package patch minor major

VERSION ?= $(shell git describe --tags --always)
# Archive names drop the leading "v", the way tag source archives do.
BARE_VERSION = $(patsubst v%,%,$(VERSION))
DIST = dist
ARCHIVE = $(DIST)/arti-pack-$(BARE_VERSION).zip

# --clean keeps the user's config and site packages off the runtimepath, so an
# installed arti-pack cannot stand in for the working tree.
test:
	nvim --clean --headless -l tests/run.lua

lint:
	luacheck lua tests

LUA_SOURCES = lua tests plugin

fmt:
	stylua $(LUA_SOURCES)

fmt-check:
	stylua --check $(LUA_SOURCES)

pre-commit:
	@uvx pre-commit run --all-files

# The prefix directory is what arti-pack's own extractor strips on install.
package:
	@mkdir -p $(DIST)
	git archive --format=zip --prefix=arti-pack-$(BARE_VERSION)/ -o $(ARCHIVE) HEAD
	@echo $(ARCHIVE)

# Mirrors the tag source archive consumers install from; assert its shape.
RUNTIME_PATHS  = lua/ plugin/ doc/ README.md
EXCLUDED_PATHS = tests/ .github/ .woodpecker/ Makefile .editorconfig .gitattributes \
                 .gitignore .luacheckrc .pre-commit-config.yaml .stylua.toml

verify-package:
	@test -f $(ARCHIVE) || { echo "verify-package: $(ARCHIVE) not built"; exit 1; }
	@names=$$(unzip -Z1 $(ARCHIVE)); \
	roots=$$(printf '%s\n' "$$names" | cut -d/ -f1 | sort -u); \
	if [ "$$(printf '%s\n' "$$roots" | wc -l)" -ne 1 ]; then \
	  echo "verify-package: expected one top-level directory, found:"; \
	  printf '  %s\n' $$roots; exit 1; \
	fi; \
	fail=0; \
	printf '%s\n' "$$names" | grep -q "^$$roots/." || \
	  { echo "verify-package: top-level $$roots is not a directory"; fail=1; }; \
	for p in $(RUNTIME_PATHS); do \
	  printf '%s\n' "$$names" | grep -q "^$$roots/$$p" || \
	    { echo "verify-package: missing runtime path $$p"; fail=1; }; \
	done; \
	for p in $(EXCLUDED_PATHS); do \
	  if printf '%s\n' "$$names" | grep -q "^$$roots/$$p"; then \
	    echo "verify-package: excluded path $$p leaked into the archive"; fail=1; \
	  fi; \
	done; \
	[ $$fail -eq 0 ] || exit 1; \
	echo "verify-package: $(ARCHIVE) ok, root $$roots"

DEFAULT_BRANCH ?= main

# Publish the release with generated notes, then push the tag; no workflow
# fills the release, so it is not drafted.
patch minor major:
	@git fetch --quiet --tags origin $(DEFAULT_BRANCH)
	@test "$$(git branch --show-current)" = "$(DEFAULT_BRANCH)" || { echo "ERROR: not on $(DEFAULT_BRANCH)"; exit 1; }
	@test -z "$$(git status --porcelain)" || { echo "ERROR: working tree not clean"; exit 1; }
	@test "$$(git rev-parse HEAD)" = "$$(git rev-parse origin/$(DEFAULT_BRANCH))" || { echo "ERROR: HEAD is not origin/$(DEFAULT_BRANCH)"; exit 1; }
	@LATEST=$$(git tag --list 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$$' | head -1); \
	NEW=$$(echo "$${LATEST:-v0.0.0}" | sed 's/^v//' | awk -F. -v b=$@ '{ \
		if (b == "major") print "v" ($$1+1) ".0.0"; \
		else if (b == "minor") print "v" $$1 "." ($$2+1) ".0"; \
		else print "v" $$1 "." $$2 "." ($$3+1) }'); \
	SHA=$$(git rev-parse HEAD); \
	gh release create "$$NEW" --target "$$SHA" --generate-notes --title "$$NEW" || exit 1; \
	git push origin "$$SHA:refs/tags/$$NEW" || { gh release delete "$$NEW" --yes; exit 1; }

SHELL := /bin/bash
.DEFAULT_GOAL := help

##> TEST=paths     test: files or directories to run instead of all of test/
##> ARGS=...       test: flutter test arguments; run: extra tool arguments
##> FILES=paths    comment-density: files to measure instead of the uncommitted changes
##> DEVICE=id      run: flutter device to run on

CARGO := env -u all_proxy -u ALL_PROXY CARGO_INCREMENTAL=0 cargo
COMMENT_FILES = $(or $(FILES),$(shell git diff HEAD --name-only --diff-filter=d; git ls-files --others --exclude-standard))

.PHONY: help setup submodules pub-get doctor hooks worktrees \
	gen gen-watch l10n frb \
	fmt fmt-check analyze test coverage lint hooks-test comment-density plugins-check setup-hooks-test \
	rust-check changelog-verify check precommit \
	core-build core-fmt core-check core-test core-sent-config core-gate core-schema \
	build-ohos package package-android package-windows package-macos package-linux package-dry manifest \
	run release-plan clean clean-core

help: ## List every target and variable
	@awk 'BEGIN { FS = ":.*## " } \
		/^##@ / { printf "\n%s\n", substr($$0, 5) } \
		/^[a-z0-9-]+:.*## / { printf "  %-18s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
	@printf '\nVariables\n'
	@sed -n 's/^##> /  /p' $(MAKEFILE_LIST)

##@ Environment

setup: submodules pub-get ## Fetch submodules and Dart packages

submodules: ## Update git submodules (Clash.Meta core sources, prism_ui)
	git submodule update --init --recursive

pub-get: ## flutter pub get
	flutter pub get

doctor: ## Report missing toolchains
	bash tool/doctor.sh

hooks: ## Install the pre-commit, pre-push and commit-msg git hooks
	pre-commit install --hook-type pre-commit --hook-type pre-push --hook-type commit-msg

worktrees: ## List worktrees with their owner tool and dirty state
	bash tool/worktrees.sh list

##@ Generate

gen: ## Run build_runner once (freezed, json, riverpod, drift)
	dart run build_runner build --delete-conflicting-outputs

gen-watch: ## Run build_runner in watch mode
	dart run build_runner watch --delete-conflicting-outputs

l10n: ## Regenerate lib/l10n from the ARB files
	flutter gen-l10n

icons: ## Regenerate the app icons, the running gradient and every tray icon
	dart run tool/generate_app_icons.dart

status-icons: ## Regenerate the tray icons only
	dart run tool/generate_status_icons.dart

frb: ## Regenerate the flutter_rust_bridge bindings of plugins/native
	cd plugins/native && flutter_rust_bridge_codegen generate

##@ Check

fmt: ## Format Dart sources in place
	dart format lib test tool plugins

fmt-check: ## Fail on unformatted Dart sources
	dart format --output=none --set-exit-if-changed lib test tool plugins

analyze: ## flutter analyze --no-fatal-infos
	flutter analyze --no-fatal-infos

test: ## Run tests through tool/test.dart; TEST=paths, ARGS=flutter test arguments
	dart run tool/test.dart $(TEST) $(if $(ARGS),-- $(ARGS))

coverage: ## Run every test with coverage
	dart run tool/test.dart -- --reporter expanded --coverage
	dart run tool/check_coverage.dart coverage/lcov.info 75

lint: ## Run the repository lint suite in test/lint
	flutter test test/lint

hooks-test: ## Test the git hook scripts in tool/hooks
	bash tool/hooks/test.sh

comment-density: ## Hold uncommitted changes, or FILES=paths, to the comment cap
	@files='$(strip $(COMMENT_FILES))'; \
	if [ -z "$$files" ]; then echo 'comment-density: nothing to measure'; \
	else tool/hooks/comment_density.sh $$files; fi

plugins-check: ## Analyze and test every plugin package
	bash tool/check_plugins.sh

setup-hooks-test: ## Test the setup_hooks package with dart test
	cd plugins/setup/setup_hooks && dart test

rust-check: ## Format check and test the Helper, `native` and Android JNI glue crates, as CI does
	$(CARGO) fmt --manifest-path services/helper/Cargo.toml -- --check
	$(CARGO) fmt --manifest-path plugins/native/rust/Cargo.toml -- --check
	$(CARGO) fmt --manifest-path android/core/jni/Cargo.toml -- --check
	$(CARGO) test --manifest-path services/helper/Cargo.toml
	$(CARGO) test --manifest-path plugins/native/rust/Cargo.toml
	$(CARGO) test --manifest-path android/core/jni/Cargo.toml --lib

##@ Go core (OpenHarmony)

core-check: ## gofmt and OpenHarmony go vet of the core wrapper
	cd core && files="$$(gofmt -l ./*.go ./ohos ./platform ./timezone ./tun)"; \
		test -z "$$files" || { echo "$$files" >&2; exit 1; }
	cd core && CGO_ENABLED=1 GOOS=openharmony GOARCH=arm64 \
		go vet "-tags=$$(sed -n 's/^tags: *//p' ../build_config.yaml)" . ./tun ./platform ./ohos

precommit: ## Run the host checks the staged, unstaged and untracked changes need
	bash tool/check_changed.sh

##@ Concord

##@ Build (HarmonyOS NEXT)

build-ohos: ## Build HarmonyOS NEXT unsigned arm64 HAP
	flutter build hap --release --target-platform ohos-arm64 --no-codesign --dart-define=APP_ENV=stable

##@ Run

run: ## Run a Developer debug build, the only kind allowed on a shared host; DEVICE=, ARGS=
	flutter run $(if $(wildcard env.json),--dart-define-from-file=env.json) --dart-define=DEVELOPER=true \
		$(if $(DEVICE),-d $(DEVICE)) $(ARGS)

##@ Clean

clean: ## flutter clean and remove dist/
	flutter clean
	rm -rf dist

clean-core: ## Drop the staged Core and the build hook cache so the next build reruns the hook
	rm -rf libclash .dart_tool/setup_build_cache

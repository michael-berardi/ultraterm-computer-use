.PHONY: build app test smoke stress check-docs check-repo ci release-package cli

build:
	swift build

app:
	./scripts/build-ultraterm-computer-use-app.sh debug

test:
	swift test
	cd clack && clack test .
	python3 test/test_contracts.py -v
	bash scripts/tests/install-dsh-mcp.test.sh

smoke:
	./scripts/run-tool-smoke-tests.sh

stress:
	./scripts/run-tool-stress-tests.sh

check-docs:
	./scripts/check-docs.sh

check-repo:
	./scripts/check-docs.sh
	./scripts/check-repo-hygiene.sh

ci:
	./scripts/ci.sh

release-package:
	./scripts/release-package.sh

cli:
	./scripts/cli.sh version

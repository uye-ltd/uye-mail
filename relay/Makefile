.PHONY: build lint test

build:
	docker build -t uye-mail-relay:local .

lint:
	../tests/lint.sh

# Fake upstream on networks without internet access; nothing is ever sent.
test: lint
	tests/stack.sh

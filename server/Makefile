.PHONY: build lint test

build:
	docker build -t uye-mail-server:local .

lint:
	../tests/lint.sh

# Networks without internet access; nothing is ever sent.
test: lint
	tests/stack.sh

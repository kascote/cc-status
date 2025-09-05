.PHONY: lint test build clean

lint:
	dart analyze

format:
	dart format .

test:
	dart test

build:
	dart compile exe bin/status.dart -o status

clean:
	rm -f status

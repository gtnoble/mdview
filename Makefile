all:
	dub build --cache=local

debug:
	dub build --cache=local --build=debug

release:
	dub build --cache=local --build=release

test:
	dub test --cache=local

clean:
	dub clean
	rm -f mdview

.PHONY: all debug release test clean

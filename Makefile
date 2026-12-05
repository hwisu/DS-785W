VERSION ?= 1.0.0

.PHONY: all build universal pkg test install uninstall clean

all: build

build:
	./Scripts/build_app.sh

universal:
	UNIVERSAL=1 VERSION=$(VERSION) ./Scripts/build_app.sh

pkg:
	./packaging/build-pkg.sh $(VERSION)

test:
	mkdir -p /tmp/swift-module-cache /tmp/clang-module-cache
	TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache \
		swift test --build-system native --disable-sandbox \
		--scratch-path /tmp/ds785w-test-build \
		-Xswiftc -module-cache-path -Xswiftc /tmp/swift-module-cache

install:
	sudo ./install.sh

uninstall:
	sudo ./uninstall.sh

clean:
	rm -rf Dist build .build /tmp/ds785w-release-build /tmp/ds785w-test-build

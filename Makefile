# Inkan: a Secure Enclave sealing helper. Needs the Xcode Command Line Tools only.
#   make         build/Inkan.app, signed ad hoc
#   make test    the test build (software key, no Touch ID, no Secure Enclave) and its tests
#   make render  PNGs of every window layout, in build/render/
#   make fuzz    the seeded fuzzer on the test build: make fuzz FUZZ=60 SEED=7
#   make mutate  mutation tester: breaks a copy of the decision code one way at a time, lists what the tests miss
#   make icon    redraws Resources/Inkan.icns from scripts/icon.py (needs uv); the .icns is committed
ARCH := $(shell uname -m)
TARGET := $(ARCH)-apple-macos12.0
FRAMEWORKS := -framework AppKit -framework CryptoKit -framework LocalAuthentication -framework LocalAuthenticationEmbeddedUI -framework Security
SOURCES := $(wildcard Sources/*.swift)
APP := build/Inkan.app

FUZZ ?= 30
SEED ?=

.PHONY: all test render fuzz mutate icon op test-op clean
all: $(APP)

$(APP): $(SOURCES) Info.plist Resources/Inkan.icns
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	swiftc -O -target $(TARGET) -module-name inkan $(FRAMEWORKS) -o $(APP)/Contents/MacOS/inkan $(SOURCES)
	cp Info.plist $(APP)/Contents/Info.plist
	cp Resources/Inkan.icns $(APP)/Contents/Resources/Inkan.icns
	codesign --force --options runtime --sign - $(APP)

# The test build swaps main.swift for Tests/, and compiles in the software key.
build/inkan-test: $(SOURCES) $(wildcard Tests/*.swift)
	mkdir -p build
	swiftc -Onone -D TEST -target $(TARGET) -module-name inkan $(FRAMEWORKS) -o $@ \
		$(filter-out Sources/main.swift,$(SOURCES)) $(wildcard Tests/*.swift)
	codesign --force --options runtime --sign - $@

test: build/inkan-test $(APP)
	build/inkan-test selftest
	Tests/e2e.sh build/inkan-test
	@! strings $(APP)/Contents/MacOS/inkan | grep -q -e SoftKey -e SoftBackend -e INKAN_TEST || { echo "FAIL  test code is in the release binary"; exit 1; }
	@echo "PASS  no test code in the release binary"

render: build/inkan-test
	build/inkan-test render build/render

fuzz: build/inkan-test
	build/inkan-test fuzz $(FUZZ) $(SEED)

icon:
	scripts/icon.py --preview

mutate:
	python3 -I scripts/mutate.py $(MUTATE)

op:
	mkdir -p build
	cd adapters/op && go build -o ../../build/inkan-op .
	codesign --force --options runtime --sign - build/inkan-op
	cd adapters/op && go build -o ../../build/inkan-op-sdk .
	codesign --force --sign - build/inkan-op-sdk

test-op:
	cd adapters/op && go vet -tags testing ./... && go test -v -tags testing ./...

clean:
	rm -rf build

SBY ?= python3 ../tools-sby/sbysrc/sby.py

.PHONY: help prove test clean

help:
	@echo "Targets:"
	@echo "  make prove  - run all four formal proofs (slow; writes results/)"
	@echo "  make test   - check recorded proof results and RTL parse (fast)"
	@echo "  make clean  - remove proof workdirs"

prove:
	cd formal && $(SBY) -f rx_core.sby -d ../results/rx_core
	cd formal && $(SBY) -f tx_core.sby -d ../results/tx_core
	cd formal && $(SBY) -f loopback.sby -d ../results/loopback
	cd formal && $(SBY) -f loopback_full.sby -d ../results/loopback_full

test:
	python3 -m unittest discover -s verification -v

clean:
	rm -rf formal/rx_core formal/tx_core formal/loopback formal/loopback_full

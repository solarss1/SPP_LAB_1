# Cross-platform Makefile for Ubuntu/macOS/Git Bash/PowerShell + GNU Make.
# Recommended Windows command style: make run-parcs WORKERS=2

JAVAC=javac
JAR=jar
SRC=src
OUT=out
LIB=$(OUT)/lib
CLASSES=$(OUT)/classes
SEQ_CLASSES=$(OUT)/seqclasses
RUNTIME=$(OUT)/runtime
LOGS=$(OUT)/logs

PARCS_JAR=$(LIB)/parcs.jar
DAEMON_JAR=$(LIB)/Daemon.jar
HOSTS_SERVER_JAR=$(LIB)/TCPHostsServer.jar
APP_JAR=$(OUT)/WordCountParcs.jar
SEQ_JAR=$(OUT)/WordCountSequential.jar

PARCS_SOURCES=$(SRC)/Main.java $(SRC)/WordCountWorker.java $(SRC)/WordCountUtil.java
SEQ_SOURCES=$(SRC)/WordCountSequential.java $(SRC)/WordCountUtil.java

INPUT?=input.txt
OUTPUT_SEQ?=$(OUT)/sequential_result.txt
OUTPUT_PARCS?=parcs_result.txt
WORKERS?=2
WORKERS_PER_DAEMON?=1

ifeq ($(OS),Windows_NT)
  PY?=py -3
  CPSEP=;
else
  PY?=python3
  CPSEP=:
endif

all: parcs sequential

$(OUT) $(LIB) $(CLASSES) $(SEQ_CLASSES) $(RUNTIME) $(LOGS):
	$(PY) -c "import os; os.makedirs(r'$@', exist_ok=True)"

parcs-lib: $(PARCS_JAR)
parcs-runtime: $(DAEMON_JAR) $(HOSTS_SERVER_JAR)
deps: parcs-lib parcs-runtime

$(PARCS_JAR): scripts/download_parcs.py | $(LIB)
	$(PY) scripts/download_parcs.py --out $(LIB) parcs.jar

$(DAEMON_JAR): scripts/download_parcs.py | $(LIB)
	$(PY) scripts/download_parcs.py --out $(LIB) Daemon.jar

$(HOSTS_SERVER_JAR): scripts/download_parcs.py | $(LIB)
	$(PY) scripts/download_parcs.py --out $(LIB) TCPHostsServer.jar

parcs: $(PARCS_JAR) | $(CLASSES)
	$(JAVAC) -encoding UTF-8 -cp "$(PARCS_JAR)" -d $(CLASSES) $(PARCS_SOURCES)
	cd $(CLASSES) && $(JAR) cf ../WordCountParcs.jar *.class

sequential: | $(SEQ_CLASSES)
	$(JAVAC) -encoding UTF-8 -d $(SEQ_CLASSES) $(SEQ_SOURCES)
	cd $(SEQ_CLASSES) && $(JAR) cfe ../WordCountSequential.jar WordCountSequential *.class

run-seq: sequential | $(OUT)
	java -jar $(SEQ_JAR) $(INPUT) $(OUTPUT_SEQ)

# Run PARCS app from out/runtime, because PARCS reads file named "server" from current directory.
# PARCS also sends files listed via curtask.addJarFile(...) from the current directory,
# therefore WordCountParcs.jar must be physically copied into out/runtime.
# For Azure, write the hosts-server private IP to out/runtime/server.
prepare-runtime: parcs | $(RUNTIME)
	$(PY) -c "import os, shutil; os.makedirs(r'$(RUNTIME)', exist_ok=True); src=r'$(OUT)/server'; dst=r'$(RUNTIME)/server'; shutil.copyfile(src, dst) if os.path.exists(src) and not os.path.exists(dst) else None"
	$(PY) -c "import shutil; shutil.copyfile(r'$(APP_JAR)', r'$(RUNTIME)/WordCountParcs.jar')"

run-parcs: prepare-runtime
	$(PY) -c "import os, sys; p=r'$(RUNTIME)/server'; sys.exit(0 if os.path.exists(p) else 1)" || (echo ERROR: $(RUNTIME)/server is missing. Put hosts-server IP there, e.g. echo 10.10.1.4 ^> $(RUNTIME)/server && exit 1)
	cd $(RUNTIME) && java -Dworkers=$(WORKERS) -Dinput=../../$(INPUT) -Doutput=$(OUTPUT_PARCS) -cp "../lib/parcs.jar$(CPSEP)WordCountParcs.jar" Main

start-local-parcs: parcs-runtime | $(RUNTIME) $(LOGS)
	WORKERS_PER_DAEMON=$(WORKERS_PER_DAEMON) $(PY) scripts/start_local_parcs.py

stop-local-parcs:
	$(PY) scripts/stop_local_parcs.py

logs-local-parcs: | $(LOGS)
	$(PY) -c "from pathlib import Path; p=Path('$(LOGS)');\nfor f in ['daemon.log','hosts-server.log']:\n print('--- '+f+' ---'); fp=p/f; print(fp.read_text(errors='ignore')[-4000:] if fp.exists() else 'missing')"

generate-large-input:
	$(PY) scripts/generate_input.py --out input_large.txt --words 500000


fix-permissions:
	@if command -v sudo >/dev/null 2>&1; then sudo chown -R $$(id -un):$$(id -gn) .; else echo "sudo not found; skip chown"; fi


benchmark-local: generate-large-input start-local-parcs sequential parcs
	java -jar $(SEQ_JAR) input_large.txt $(OUT)/sequential_large_result.txt
	$(MAKE) run-parcs INPUT=input_large.txt WORKERS=1
	$(MAKE) run-parcs INPUT=input_large.txt WORKERS=2
	$(MAKE) run-parcs INPUT=input_large.txt WORKERS=4

clean:
	$(PY) -c "import shutil, os; [shutil.rmtree(p, ignore_errors=True) for p in [r'$(CLASSES)', r'$(SEQ_CLASSES)']]; [os.remove(p) for p in [r'$(APP_JAR)', r'$(SEQ_JAR)'] if os.path.exists(p)]"

clean-runtime: stop-local-parcs
	$(PY) -c "import shutil; shutil.rmtree(r'$(RUNTIME)', ignore_errors=True); shutil.rmtree(r'$(LOGS)', ignore_errors=True)"

clean-all: stop-local-parcs
	$(PY) -c "import shutil; shutil.rmtree(r'$(OUT)', ignore_errors=True)"

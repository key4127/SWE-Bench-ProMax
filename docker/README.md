# Task images

Each instance names its own Docker image in the `image_name` field: `key4127/refactor-dockerhub:<instance_id>`
for V1 (`data/swe-bench-promax.json`) and `key4127/refactor-dockerhub:v2-<instance_id>` for V2
(`data/v2/swe-bench-promax.json`). The evaluator pulls them itself, so nothing here is needed to run the
benchmark.

Every published image satisfies the same contract:

- the reference patch passes and the empty patch fails, under `--network none`;
- `/testbed` is checked out at the instance's `base_commit`, and no upstream history newer than that
  commit is reachable or present in the object store;
- `git status` is clean in a fresh container, so a patch collected with `git add -A` / `git diff`
  contains only what the agent changed;
- a fresh container holds neither the task's test patch nor compiled output of the graded tests or of
  the reference patch — the evaluation script carries the test patch and writes it out at grading time;
- the dependency caches the evaluation needs are baked in, so grading never reaches the network.

Evaluation runs with `--network none`, 12 GB of memory and 4 CPUs.

The rest of this directory builds the **V1** images. The V2 images come from a separate pipeline, of
which `warmup-v2/` and `cleanup-v2/` are the two steps that have scripts worth publishing.

## What the build does

1. **Pins history to the base commit** (`strip_future_history.sh`): deletes every ref that is not an
   ancestor of `HEAD`, removes remotes, expires reflogs and prunes unreachable objects, in `/testbed`
   and in its submodules. `HEAD`, its history and the working tree are unchanged, and the build fails
   if any commit outside `HEAD`'s history remains. This is the same approach as the official SWE-bench
   harness. Repositories whose working tree shows mode-only changes get `core.fileMode=false`, so
   `git status` / `git diff` show only real edits.
2. **Bakes in offline test dependencies for 11 instances** (`warmup/`): six Angular instances fetch
   Bazel at test time, and four PlantUML and one Hibernate instance need Gradle jars that
   `gradlew --offline` expects to find locally. Their image runs the instance's own eval script once at
   build time with the empty patch and network on, then removes everything that run created under
   `/testbed`.
3. **Normalizes the image environment** (`Dockerfile.clean`): clears build-site HTTP proxy settings from
   the ENV, sets the working directory to `/testbed`, and creates `/logs`.
4. **Makes `git status` clean in a fresh container**: the image's own untracked files are listed in
   `.git/info/exclude`, and the image's own edits to tracked files are marked skip-worktree. HEAD and
   file contents are unchanged.
5. **Adds agent install prerequisites for 15 images** (`Dockerfile.agent-deps`, list in
   `agent_deps.txt`): agents that install themselves inside the task container (`mini-swe-agent`,
   `codex`, `claude-code`, ...) check for `curl`, `bash`, `git`, `gcc` and `make` and otherwise fall
   back to `apt-get install`. These images get those packages, nothing else; nothing under `/testbed`
   changes, and cgo defaults are unchanged.

Every image is then checked with `src/evaluation/test_run.py` under `--network none`: the reference
patch passes, the empty patch fails.

## V2 warm-up (`warmup-v2/`)

`apache__kafka-22505` runs `:raft:checkstyleMain`, which resolves the `com.gradleup.shadow` plugin and
`checkstyle` from Maven. Its `warmup.sh` runs the instance's own eval script once at build time with the
empty patch and network on, resolves every resolvable Gradle configuration, then deletes everything that
run created — under `/testbed`, and under `/tmp`, where the eval script writes the test patch.

```bash
docker build --build-arg BASE=<image before this step> docker/warmup-v2/apache__kafka-22505
```

## V2 cleanup (`cleanup-v2/`)

A pass over all 80 V2 images removes build-time logs/artifacts under `/tmp` and `/var/tmp` (preserving
third-party offline tokenizer cache `/tmp/data-gym-cache`), Python bytecode and pytest caches
(`__pycache__`, `*.pyc`, `.pytest_cache`), Rust `target/`, Go build caches, CMake test outputs, and
for the 15 instances listed in `wipe_build_outputs.txt`, untracked build-output directories. `/logs`
is created as in V1, and each published V2 image is flattened to a single layer (`docker export | docker import`,
preserving `ENV`, `WORKDIR`, `USER`, `ENTRYPOINT`, and `SHELL`) so no lower layer retains build-time
test patches or scripts.

```bash
docker build --build-arg BASE=<image before this step> --build-arg WIPE_BUILD=<0|1> docker/cleanup-v2
```

## Rebuild

These scripts rebuild the **V1** images and read the V1 data files only.

```bash
bash docker/build_images.sh <your-repo>                  # all instances
bash docker/build_images.sh <your-repo> <instance_id>    # some instances
bash docker/check_images.sh <your-repo>                  # V1: HEAD == base commit, no leaks or bad history
bash docker/check_images.sh <your-repo> --v2             # V2: HEAD == base commit, no leaks or bad history
```

Builds run one at a time with the classic builder: with Docker 20.10's built-in BuildKit, building
several tags of the same local repository at once can resolve `FROM` to the wrong tag.

# Task images

Each instance names its own Docker image in the `image_name` field: `key4127/refactor-dockerhub:<instance_id>`
for V1 (`data/swe-bench-promax.json`) and `key4127/refactor-dockerhub:v2-<instance_id>` for V2
(`data/v2/swe-bench-promax.json`). The evaluator pulls them itself, so nothing here is needed to run the
benchmark.

The rest of this directory is what rebuilds the **V1** images from the original ones; the V2 images were
built separately, and `warmup-v2/` and `cleanup-v2/` record the further steps they needed. For both
versions every image satisfies the same contract: the reference patch passes, the empty patch fails,
`git status` is clean in a fresh container, upstream history newer than the base commit is absent, and
a fresh container holds neither the task's test patch nor compiled output of the graded tests or of the
reference patch — the evaluation script carries the test patch and writes it out at grading time. Both
run with `--network none`, 12 GB of memory and 4 CPUs.

## What the build changes

1. **Upstream history newer than the base commit is removed** (`strip_future_history.sh`). The original
   images kept every branch and tag of the upstream clone, so `git log --all` / `git show <sha>` inside
   `/testbed` could reach the commit that fixed the issue (169 of 170 images exposed such commits; an
   agent was observed copying the fix this way). The script deletes every ref that is not an ancestor of
   `HEAD`, removes remotes, expires reflogs and prunes unreachable objects, in `/testbed` and in its
   submodules. `HEAD`, its history and the working tree are unchanged; the build fails if any commit
   outside `HEAD`'s history remains. The same approach is used by the official SWE-bench harness.
   Repositories whose working tree shows mode-only changes (the original build ran `chmod` on the whole
   tree) get `core.fileMode=false`, so `git status` / `git diff` show only real edits.
2. **Offline test dependencies are baked in for 11 instances** (`warmup/`): six Angular instances download
   Bazel at test time, and four PlantUML and one Hibernate instance miss Gradle jars that
   `gradlew --offline` needs. Their image runs the instance's own eval script once at build time with the
   empty patch and network on, then removes everything that run created under `/testbed`.

Every image passes the reference patch and fails the empty patch with `src/evaluation/test_run.py`
under `--network none`.

3. **Build-site HTTP proxy settings are cleared** from the image ENV (some original images carried an
   unreachable proxy), the working directory is `/testbed`, and `/logs` exists (used by Harbor).

4. **`git status` is clean in a fresh container.** The image's own untracked files are listed in
   `.git/info/exclude` (19 images ship build outputs or generated files), and the image's own edits to
   tracked files are marked skip-worktree (2 Bazel images rewrite `.bazelversion`). A candidate patch
   collected with `git add -A` / `git diff` then contains only what the agent changed.

5. **Agent install prerequisites for 15 images** (`Dockerfile.agent-deps`, list in `agent_deps.txt`).
   Agents that install themselves inside the task container (Harbor's `mini-swe-agent`, `codex`,
   `claude-code`, ...) need `curl`, `bash`, `git`, `gcc` and `make`, and fall back to `apt-get install`
   when one is missing. 12 images (11 C/C++, 1 Go) lacked `curl` and 3 Java images lacked `gcc`/`make`; they get those
   packages, nothing else. All Go images already had `gcc`, so cgo defaults are unchanged.

## V2 warm-up (`warmup-v2/`)

One V2 instance needed the same treatment as the 11 V1 ones. `apache__kafka-22505` runs
`:raft:checkstyleMain`, which resolves the `com.gradleup.shadow` plugin and `checkstyle` from Maven;
with `--network none` the reference patch failed on an otherwise valid image. Its `warmup.sh` runs the
instance's own eval script once at build time with the empty patch and network on, resolves every
resolvable Gradle configuration, then deletes everything that run created — under `/testbed`, and under
`/tmp`, where the eval script writes the hidden test patch. The published image already contains this
step; the directory records how it was made:

```bash
docker build --build-arg BASE=<image before this step> docker/warmup-v2/apache__kafka-22505
```

The image this step was applied to is an intermediate one that is not published, so the directory is a
record of how the published image was produced rather than something to re-run from a clean checkout.

## V2 cleanup (`cleanup-v2/`)

A pass over all 80 V2 images removes what the original build left behind inside the container: its own
scripts and logs under `/tmp`, and, for the 15 instances listed in `wipe_build_outputs.txt`, build
output (`target/`, `build/`, `dist/`) that had been produced after the reference patch was applied, so
that compiled forms of the graded tests and of the fix were readable under `/testbed`. The pass deletes
every build-output directory that holds no tracked file, which is the state of a fresh checkout; the
evaluation script rebuilds what it needs. `/logs` is created, as in V1.

```bash
docker build --build-arg BASE=<image before this step> --build-arg WIPE_BUILD=<0|1> docker/cleanup-v2
```

As with `warmup-v2/`, the base image is an unpublished intermediate, so this directory records how the
published images were produced. After the pass, all 80 images satisfy the contract above.

## Rebuild

These scripts rebuild the **V1** images and read the V1 data files only; the V2 images came from a
separate pipeline that is not part of this repository.

```bash
bash docker/build_images.sh <your-repo>                  # all instances
bash docker/build_images.sh <your-repo> <instance_id>    # some instances
bash docker/check_images.sh <your-repo>                  # HEAD == base commit, no newer commits
```

Builds run one at a time with the classic builder: with Docker 20.10's built-in BuildKit, building
several tags of the same local repository at once can resolve `FROM` to the wrong tag.

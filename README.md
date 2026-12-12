<div align="center">

# 🚀 SWE-Bench-ProMax

### A Contamination-Resistant Benchmark for Large-Scale Multilingual Code Refactoring

**[📄 Paper](https://arxiv.org/abs/2608.09802)** ·
**[📊 Dataset](https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax)** ·
**[⚙️ Evaluation](#️-evaluation)** ·
**[📬 Contact](mailto:yuling.shi@sjtu.edu.cn)**

<br>

<a href="https://arxiv.org/abs/2608.09802"><img src="https://img.shields.io/badge/arXiv-2608.09802-b31b1b?style=for-the-badge&logo=arxiv&logoColor=white" alt="arXiv"></a>
<a href="https://huggingface.co/datasets/swe-bench-promax/SWE-Bench-ProMax"><img src="https://img.shields.io/badge/🤗%20Dataset-SWE--Bench--ProMax-ffcc4d?style=for-the-badge" alt="Hugging Face Dataset"></a>
<img src="https://img.shields.io/badge/COLM-2026-4b44ce?style=for-the-badge" alt="COLM 2026">
<img src="https://img.shields.io/badge/Languages-7-2ea44f?style=for-the-badge" alt="Languages">
<img src="https://img.shields.io/badge/License-Research-lightgrey?style=for-the-badge" alt="License">

</div>

---

**SWE-Bench-ProMax** is a multi-language benchmark for large-scale, cross-file code refactoring, accepted to **COLM 2026**. All task instances are collected from real-world GitHub issues created **after 2025**, substantially reducing the risk of training-data contamination for contemporary language models. Each instance provides a task description, repository metadata, a reference patch, an evaluation test patch, and container-oriented metadata for reproducible, patch-based evaluation.

We are actively maintaining this benchmark. **V2 is now available** — a new set of 80 tasks collected from issues created **after 2026**, every one of them rigorously reviewed by hand. V1 remains available and fully supported, and we will keep refreshing the benchmark over time to keep it contamination-resistant and up to date.

## 📰 News & Timeline

- **[Ongoing]** 🚧 More tasks and continuous updates are planned. **If you are interested in collaborating, we would love to hear from you** — feel free to reach out via [email](mailto:yuling.shi@sjtu.edu.cn) or open an issue.
- **[2026-12]** 📈 **V2 baseline results** — five frontier models on all 80 tasks, 20.0%–28.8%. See [V2 Results](#-v2-results).
- **[2026-12]** 🎉 **V2 is out!** 80 new tasks from post-2026 issues, every task rigorously reviewed. **Try it and tell us what you find** — we would love your feedback.
- **[2026-12]** 🔧 V2 eval-script fix: the graded test files are restored to the base commit before the test patch is applied, so a candidate patch that also edits those tests no longer scores 0 without being tested. Re-run any V2 results produced before 2026-12-11.
- **[2026-07]** 🎉 SWE-Bench-ProMax is accepted to **COLM 2026**.
- **[2026-04]** ✅ Benchmark construction completed.

## 📦 Repository Contents

- `data/swe-bench-promax.json`, `data/eval.json`: **V1** instances and evaluation scripts (keyed by `instance_id`).
- `data/v2/swe-bench-promax.json`, `data/v2/eval.json`: **V2** instances and evaluation scripts, same format.
- `src/evaluation/test_run.py`: Docker-based evaluation runner for model patches.
- `src/inference/run_mini_swe_agent.py`: runs [mini-swe-agent](https://github.com/SWE-agent/mini-swe-agent) on the instances and writes `preds.json` for the evaluator.
- `src/pipeline/`: data collection utilities used to build the benchmark.

## 📊 Dataset Summary

Both versions use the same record format, the same evaluation runner, and the same `test` split. Pick either one, or run both.

| | V1 | V2 |
| --- | ---: | ---: |
| Instances | 170 | 80 |
| Issues created | after 2025 | after 2026 |
| Instances file | `data/swe-bench-promax.json` | `data/v2/swe-bench-promax.json` |
| Evaluation file | `data/eval.json` | `data/v2/eval.json` |

Both cover the same seven languages: C, C++, Go, Java, Python, Rust, TypeScript.

## 🌐 Language Coverage

| Language | V1 | V2 |
| --- | ---: | ---: |
| C | 20 | 10 |
| C++ | 22 | 7 |
| Go | 23 | 10 |
| Java | 26 | 9 |
| Python | 29 | 14 |
| Rust | 22 | 9 |
| TypeScript | 28 | 21 |

## 📈 V2 Results

<p align="center">
  <img src="assets/promax_v2_pass_rate.png" alt="Pass rate by model and language on SWE-Bench-ProMax v2" width="100%">
</p>

## 🚀 Quick Start

Load the benchmark records from the local JSON file:

```python
import json

with open("data/swe-bench-promax.json", encoding="utf-8") as f:
    dataset = json.load(f)

print(len(dataset))
print(dataset[0]["instance_id"])
```

Load the evaluation metadata:

```python
import json

with open("data/eval.json", encoding="utf-8") as f:
    eval_metadata = json.load(f)

first_instance_id = next(iter(eval_metadata))
print(first_instance_id)
print(eval_metadata[first_instance_id]["eval_script"])
```

For V2, read `data/v2/swe-bench-promax.json` and `data/v2/eval.json` instead — the format is identical.

## 🤖 Running an Agent

`src/inference/run_mini_swe_agent.py` runs [mini-swe-agent](https://github.com/SWE-agent/mini-swe-agent) on the benchmark and writes a `preds.json` the evaluator reads directly. The agent runs on the host and executes its commands in the task container with `docker exec`. The container has **no network** (`--network none`), so the agent cannot download the upstream fix; only the model calls leave the host. The task container is capped at 12 GB memory and 4 CPUs, the same as during evaluation.

For each instance the script starts the task image, gives the agent the issue text (with one line saying the repository is at `/testbed` and existing tests should not be modified), runs mini-swe-agent's default `mini` config with a two-hour wall-clock limit, then saves everything the agent changed relative to the base commit (`git diff --binary`, new files included) as the instance's `model_patch`.

```bash
pip install mini-swe-agent==2.4.6
export OPENAI_API_KEY=...                        # any litellm-supported provider works
export OPENAI_BASE_URL=https://your-endpoint/v1  # for OpenAI-compatible endpoints

python src/inference/run_mini_swe_agent.py \
  --model openai/your-model \
  --workers 4 \
  --output runs/my_model

python src/evaluation/test_run.py \
  --pred runs/my_model/preds.json \
  --golden ./data/swe-bench-promax.json \
  --eval ./data/eval.json \
  --output runs/my_model/pass_rate.json \
  --workers 4
```

Use `--instance-ids ids.txt` (one id per line) to run a subset, and `--time-limit`, `--step-limit`, `--cost-limit` to change the limits. Each instance's trajectory and run summary are saved under `runs/my_model/<instance_id>/`; finished instances are skipped when the command is rerun.

## ⚙️ Evaluation

The evaluation runner compares model patches against the reference patches and writes a pass-rate report. It expects Docker to be available because each instance is evaluated inside its task container.

Prepare a predictions file such as `preds.json`:

```json
[
  {
    "instance_id": "example_instance_id",
    "model_patch": "diff --git ..."
  }
]
```

Run the evaluator:

```bash
python src/evaluation/test_run.py \
  --pred ./preds.json \
  --golden ./data/swe-bench-promax.json \
  --eval ./data/eval.json \
  --output ./pass_rate.json \
  --workers 1
```

To evaluate on V2, point `--golden` and `--eval` at the V2 files:

```bash
python src/evaluation/test_run.py \
  --pred ./preds.json \
  --golden ./data/v2/swe-bench-promax.json \
  --eval ./data/v2/eval.json \
  --output ./pass_rate.json \
  --workers 1
```

Use `--workers` to evaluate multiple instances in parallel. Add `--cleanup` if you want the runner to remove Docker images after evaluation.

Nothing beyond Python 3 and Docker is needed: the runner uses only the standard library, each instance's evaluation script carries its own test patch, and every task image ships the dependency caches its build needs, so evaluation runs with `--network none`. Task images are pulled from Docker Hub on first use, or pass `--local-images-only` to use images you already have.

Nine V2 evaluation scripts build with `cmake --build build -j "${PROMAX_BUILD_JOBS:-4}"`; the default matches the container's CPU cap, and raising it needs more memory than the 12 GB default.

## 📝 Change Log

- 2026-12-11: **V2 eval scripts restore the graded test files before applying the test patch.**
  - 71 of the 80 V2 scripts applied the test patch straight onto the candidate-modified tree. A candidate
    patch that also updated a test file the test patch touches made that apply fail, and the task scored 0
    without the tests ever running. The scripts now restore every path the test patch touches to the base
    commit first -- both sides of a rename, which 12 of the 80 test patches contain -- as the other 9 V2
    scripts and all V1 scripts already did. The reference patch never touches a test-patch path (0 of 80),
    so reference grading is unchanged: reference passes and empty patch fails on all 80.
- 2026-12-09: **V2 release — 80 new tasks.**
  - Collected from issues created after 2026.
  - Every task is rigorously reviewed.
- 2026-11-21: Agent runner and agent-install prerequisites.
  - **`src/inference/run_mini_swe_agent.py`** runs mini-swe-agent on the benchmark with the task container offline and writes `preds.json` for `test_run.py` (see [Running an Agent](#-running-an-agent)).
  - **15 images gained `curl` (12) or `gcc`/`make` (3)**, which agents that install themselves inside the task container check for (see `docker/README.md`). Reference patch passes and empty patch fails on all 15.
- 2026-11-20: Rebuilt the task images and fixed several eval scripts.
  - **Removed upstream history newer than each task's base commit from the images.** The previous images kept the upstream clone's branches and tags, so the commit that fixed the issue could be read with `git log --all` / `git show`. See `docker/README.md`.
  - **Eval scripts now fail when the build step fails** (21 scripts). Before, a failed build fell through to a stale test binary left in the image, so `deskflow__deskflow-c_5fa70d0` and `bloomberg__blazingmq-827` passed with an empty patch. `tools/make_eval_fix.py` regenerates the change.
  - **11 images now include the dependencies their offline eval needs** (Angular: Bazel; PlantUML / Hibernate: Gradle jars).
  - **Evaluation containers are capped at 12 GB memory and 4 CPUs** (`PROMAX_DOCKER_MEMORY` / `PROMAX_DOCKER_CPUS`, empty string disables). Without a cap, the empty-patch run of `astral-sh__ruff-20041` grew to over 150 GB.
  - All 170 instances: reference patch passes, empty patch fails (`src/evaluation/test_run.py`, `--network none`).
- 2026-08-26: Fixed the evaluation runner so benchmark instances can be evaluated offline. Docker evaluation containers now default to an isolated network configuration and offline package-manager settings, and `--local-images-only` can be used to skip pulling images during evaluation.

## 🗂️ Data Structure

Each benchmark record includes the core fields below:

| Field | Description |
| --- | --- |
| `instance_id` | Unique identifier for the task. |
| `repo` | GitHub repository in `owner/name` form. |
| `language` | Primary programming language for the task. |
| `problem_statement` | Natural-language issue or task description. |
| `hints_text` | Optional guidance associated with the task. |
| `base_commit` | Repository commit before the target fix. |
| `environment_setup_commit` | Commit used for environment preparation. |
| `patch` | Reference solution patch. |
| `test_patch` | Test patch used during evaluation. |
| `image_name` | Container image name for the task environment. |
| `working_dir` | Repository path inside the evaluation environment. |
| `created_at` | Source timestamp as Unix seconds. |

Each `data/eval.json` entry is keyed by the same `instance_id` and contains:

| Field | Description |
| --- | --- |
| `instance_id` | Matching benchmark instance identifier. |
| `eval_script` | Shell script used to run the task-specific evaluation. |

## 🔧 Data Collection

The collection utilities live under `src/pipeline/`. See `src/pipeline/collection/README.md` for the collection workflow and required environment variables.

## 🗺️ Roadmap

- [x] v1 release: 170 instances across 7 languages, built from post-2025 issues.
- [x] v2 release: 80 instances across 7 languages, built from post-2026 issues.
- [x] v2 baseline results for five frontier models.
- [ ] Continuous updates to keep the benchmark contamination-resistant.

## 📖 Citation

If you find SWE-Bench-ProMax useful, please cite:

```bibtex
@misc{shi2026swe,
      title={SWE-Bench ProMax: Benchmarking Agents on Large-Scale Multilingual Code Refactoring}, 
      author={Yuling Shi and Jinghan Xu and Kelin Fu and Wenhao Zeng and Shilin He and Lei Zhang and Yue Liu and Zelin Zhao and Terry Yue Zhuo and Jialun Cao and Siyu Ye and Tianyu Liu and Kai Cai and Shing-Chi Cheung and Xiaodong Gu},
      year={2026},
      eprint={2608.09802},
      archivePrefix={arXiv},
      primaryClass={cs.CL},
      url={https://arxiv.org/abs/2608.09802}, 
}
```

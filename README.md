# aws-gpu-agent

### An AI agent skill that launches and drives AWS EC2 GPUs for LLM work.

Ask your agent to "launch a G5 instance and run my training" and it can create
the EC2 instance, push your repo, start long jobs in tmux, stream logs, pull
outputs, and remind you to shut the instance down. The skill is powered by one
small Bash wrapper around the AWS CLI, so it also works as a plain CLI.

## Agent setup

Install the skill first, then do the one-time AWS setup below. After that, the
agent can handle EC2 lifecycle, code upload, training, inference, logs, result
download, and shutdown.

### 1. Install the agent skill

**Claude Code:**

```text
/plugin marketplace add AlexBodner/aws-gpu-agent
/plugin install aws-gpu-agent@alexbodner-aws-gpu-agent
```

**Codex CLI:**

```bash
# 1. Install the CLI wrapper the agent will call
curl -fsSL https://raw.githubusercontent.com/AlexBodner/aws-gpu-agent/main/install.sh | bash

# 2. Add the skill to your project (or ~/.codex/skills/ for global use)
mkdir -p .codex/skills/aws-gpu-agent
curl -fsSL https://raw.githubusercontent.com/AlexBodner/aws-gpu-agent/main/.codex/skills/aws-gpu-agent/SKILL.md \
  -o .codex/skills/aws-gpu-agent/SKILL.md
```

The installer drops `aws-gpu` into `~/.local/bin` - make sure that directory is
on your `PATH`.

### 2. Install AWS prerequisites

The agent can run `aws-gpu` commands for you, but your machine still needs the
AWS CLI, active credentials, a default region, and EC2 GPU quota.

```bash
# macOS:
brew install awscli

# Other platforms:
# https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html

aws configure
# or, if your account uses IAM Identity Center:
aws sso login

aws configure set region us-east-1
```

Check that setup is ready:

```bash
aws sts get-caller-identity
aws configure get region
```

You also need **EC2 GPU quota**. New accounts often start low or at 0 for GPU
families. In **Service Quotas**, request the quota for the instance family you
plan to use, such as:

- `Running On-Demand G and VT instances` for G5/G6 inference and fine-tuning
- `Running On-Demand P instances` for P4/P5 A100/H100 training
- the matching Spot quota if you plan to use `SPOT=1`

### 3. Tell the agent what you want

> "Launch a `g5.xlarge`, push this repo, and start `train.py` in tmux."
> "Tail the training log." · "Pull the checkpoints and stop the instance."

The agent runs the right commands under the hood and reads the output back for you.

---

## Use it as a plain CLI too

```bash
NAME=llm INSTANCE_TYPE=g5.xlarge REGION=us-east-1 aws-gpu create
NAME=llm REGION=us-east-1 aws-gpu push ~/my-project
NAME=llm REGION=us-east-1 aws-gpu run "cd my-project && python train.py" train
NAME=llm REGION=us-east-1 aws-gpu logs train.log
NAME=llm REGION=us-east-1 aws-gpu pull my-project/outputs ./outputs
NAME=llm REGION=us-east-1 aws-gpu stop
```

If you only want the CLI without the agent skill, install it directly:

```bash
curl -fsSL https://raw.githubusercontent.com/AlexBodner/aws-gpu-agent/main/install.sh | bash
```

---

## Why

AWS is powerful for AI work, but the path from "I need a GPU" to "my training is
running and I can recover the outputs" crosses AMIs, key pairs, security groups,
quotas, SSH, tmux, and lifecycle cleanup. `aws-gpu` gives an agent (or you) the
commands that matter: **create, push, run, logs, pull, stop**.

- **Built for agents.** Commands run locally and return output, so an agent can
  operate without living in an interactive SSH shell.
- **Uses AWS Deep Learning AMIs.** By default, the latest PyTorch GPU DLAMI is
  resolved through AWS's public SSM parameter.
- **Private repos stay private.** `push` uploads a local archive; GitHub
  credentials do not need to live on the instance.
- **Long jobs survive disconnects.** `run` uses tmux and `wait` can block until
  the session ends.
- **Cost-aware workflow.** `stop` keeps the disk; `delete` terminates the
  instance and deletes the root EBS volume.

---

## Manual / standalone install

<details>
<summary>Without the installer script</summary>

```bash
curl -fsSL https://raw.githubusercontent.com/AlexBodner/aws-gpu-agent/main/aws-gpu.sh \
  -o ~/.local/bin/aws-gpu && chmod +x ~/.local/bin/aws-gpu
```

Or just clone and run `./aws-gpu.sh`.
</details>

### Prerequisites

```bash
brew install awscli     # or: https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html
aws configure           # or: aws sso login
aws configure set region us-east-1
```

You also need EC2 GPU quota for the instance family you want to run.

---

## Quickstart

```bash
# 1. Create an instance.
NAME=llm INSTANCE_TYPE=g5.xlarge REGION=us-east-1 aws-gpu create

# 2. Confirm the GPU is visible.
NAME=llm REGION=us-east-1 aws-gpu status

# 3. Upload committed files from your repo.
NAME=llm REGION=us-east-1 aws-gpu push ~/path/to/project

# 4. Install dependencies.
NAME=llm REGION=us-east-1 aws-gpu ssh "cd project && pip install -r requirements.txt"

# 5. Launch a long training job in tmux.
NAME=llm REGION=us-east-1 aws-gpu run "cd project && python train.py" train

# 6. Watch it.
NAME=llm REGION=us-east-1 aws-gpu logs train.log
NAME=llm REGION=us-east-1 aws-gpu status
NAME=llm REGION=us-east-1 aws-gpu wait train

# 7. Get outputs and stop billing.
NAME=llm REGION=us-east-1 aws-gpu pull project/outputs ./outputs
NAME=llm REGION=us-east-1 aws-gpu stop
```

Use the same `NAME` and `REGION` for every command targeting a given instance.

---

## Commands

| Command | What it does |
|---|---|
| `create` | Create an EC2 GPU instance |
| `push <dir> [dest]` | Upload a local repo/dir (`git archive` for git repos) |
| `ssh "<cmd>"` | Run one command on the instance |
| `shell` | Open interactive SSH |
| `run "<cmd>" [session]` | Run a long job in tmux |
| `wait [session]` | Block until a tmux session ends |
| `logs <remote-file>` | `tail -f` a remote log |
| `status` | tmux sessions, `nvidia-smi`, and cloud-init status |
| `pull <remote> [local]` | Download files from the instance |
| `put <local> <remote>` | Upload files to the instance |
| `list` | List running/stopped instances |
| `start` / `stop` / `delete` | Lifecycle controls |

---

## Configuration

| Var | Default | Notes |
|---|---|---|
| `NAME` | `aws-gpu` | Instance name tag |
| `REGION` | `us-east-1` | Also reads `AWS_REGION` / `AWS_DEFAULT_REGION` |
| `AWS_PROFILE` | empty | Optional AWS CLI profile |
| `INSTANCE_TYPE` | `g5.xlarge` | Good default for A10G inference/fine-tuning |
| `AMI_ID` | empty | Override automatic DLAMI lookup |
| `AMI_SSM_PARAMETER` | latest PyTorch GPU DLAMI | Public SSM parameter path |
| `KEY_NAME` | `aws-gpu-agent` | EC2 key pair name |
| `KEY_FILE` | `~/.ssh/aws-gpu-agent.pem` | Private key path |
| `SECURITY_GROUP_NAME` | `aws-gpu-agent-ssh` | Opens SSH from your current public IP |
| `VOLUME_SIZE` | `200` | Root EBS size in GB |
| `SSH_USER` | `ubuntu` | DLAMI SSH user |
| `SPOT` | `0` | `1` = Spot instance |

### Instance suggestions

| `INSTANCE_TYPE=` | GPU | Good for |
|---|---|---|
| `g5.xlarge` | 1x NVIDIA A10G 24 GB | inference, small fine-tunes |
| `g5.2xlarge` | 1x NVIDIA A10G 24 GB | more CPU/RAM around the same GPU |
| `g6.xlarge` | 1x NVIDIA L4 24 GB | inference where G6 is available |
| `p4d.24xlarge` | 8x NVIDIA A100 40 GB | distributed training |
| `p5.48xlarge` | 8x NVIDIA H100 80 GB | large training runs |

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `AuthFailure` / `Unable to locate credentials` | Run `aws configure` or `aws sso login`. |
| `VcpuLimitExceeded` / quota error | Request the matching EC2 GPU quota in Service Quotas. |
| `InsufficientInstanceCapacity` | Try another Availability Zone/region or a different GPU family. |
| `EC2 key pair exists, but KEY_FILE is missing` | Set `KEY_FILE` to the matching private key or choose a new `KEY_NAME`. |
| SSH timeout right after create | Wait for boot/cloud-init, then retry `status`. |
| `nvidia-smi` fails | The instance may still be booting or the selected AMI is not GPU-enabled. |
| Surprise bill | Run `aws-gpu list`, then `stop` or `delete` instances you no longer need. |

---

## Cost warning

EC2 GPU instances bill while running. Use `aws-gpu stop` when idle to keep the
EBS disk and environment, or `aws-gpu delete` when finished to terminate the
instance and delete the root volume. Spot can be cheaper with `SPOT=1`, but your
instance can be interrupted.

---

## License

MIT - see [LICENSE](LICENSE). Contributions welcome.

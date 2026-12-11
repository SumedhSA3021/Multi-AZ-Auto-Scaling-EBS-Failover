# StrataPulse — Multi-AZ Auto-Scaling & EBS Failover

**Elastic Compute & Persistent Storage Telemetry Platform on AWS**

[![CI](https://github.com/SumedhSA3021/Multi-AZ-Auto-Scaling-EBS-Failover/actions/workflows/ci.yml/badge.svg)](https://github.com/SumedhSA3021/Multi-AZ-Auto-Scaling-EBS-Failover/actions/workflows/ci.yml)
![Python 3.12](https://img.shields.io/badge/Python-3.12-3776AB?logo=python&logoColor=white)
![FastAPI](https://img.shields.io/badge/FastAPI-0.115+-009688?logo=fastapi&logoColor=white)
![React 18](https://img.shields.io/badge/React-18-61DAFB?logo=react&logoColor=black)
![PostgreSQL 17](https://img.shields.io/badge/PostgreSQL-17-4169E1?logo=postgresql&logoColor=white)
![AWS CLI v2](https://img.shields.io/badge/AWS_CLI-v2-FF9900?logo=amazonwebservices&logoColor=black)
![License: MIT](https://img.shields.io/badge/License-MIT-27272A)

StrataPulse is a production-styled, AWS Free Tier–compatible cloud engineering platform that proves **stateless compute elasticity** (Multi-AZ EC2 Auto Scaling behind an Application Load Balancer) alongside **stateful storage durability** (PostgreSQL 17 backed by an encrypted, survivable secondary `gp3` EBS volume with `DeleteOnTermination=false`).

---

## Live Telemetry Console (Verified Multi-AZ Scale-Out)

Real-time infrastructure console built with React, Tailwind CSS, and Recharts, reading live EC2 IMDSv2 metadata (`instance-id`, `availability-zone`) from inside a hardened Docker container and tracking cross-node ALB traffic distribution in PostgreSQL 17.

![StrataPulse Traffic Distribution by Node across Auto Scaling EC2 instances](docs/assets/traffic-distribution.png)

---

## System Architecture

```text
                             [ Internet / Users ]
                                       |
                                       v
                      +-----------------------------------+
                      |    Application Load Balancer      |  (Multi-AZ Public Subnets)
                      |    HTTP :80  -->  Target Group    |
                      +----------------+------------------+
                                       |  Health Check: GET /api/health (:8000)
                    +------------------+------------------+
                    v                                     v
      +---------------------------+         +---------------------------+
      |  EC2 App Node 1 (t3.micro)|         |  EC2 App Node N (t3.micro)|
      |  [Auto Scaling Group]     |<------->|  [Auto Scaling Group]     |
      |  Docker: React + FastAPI  |  Scale  |  Docker: React + FastAPI  |
      |  IMDSv2 (HopLimit = 2)    |  1 -> 3 |  IMDSv2 (HopLimit = 2)    |
      |  IAM: ECR Pull + SSM      |         |  IAM: ECR Pull + SSM      |
      +-------------+-------------+         +-------------+-------------+
                    |                                     |
                    +------------------+------------------+
                                       |  TCP :5432 (db-sg allows app-sg only)
                                       v
                      +-----------------------------------+
                      |   Stateful DB EC2 (t3.micro)      |  (Pinned AZ + Private IP)
                      |   PostgreSQL 17                   |
                      |   PGDATA: /mnt/db-data/postgresql |
                      +----------------+------------------+
                                       |  Block Device (/dev/nvme1n1)
                                       v
                      +-----------------------------------+
                      |  Secondary EBS Volume (10GB gp3)  |
                      |  - KMS Encrypted (aws/ebs)        |
                      |  - DeleteOnTermination: FALSE     |
                      |  - Mounted via UUID in /etc/fstab |
                      +----------------+------------------+
                                       |  Automated Policy (Tag: Backup=True)
                                       v
                      +-----------------------------------+
                      |    EBS Snapshots (DLM Policy)     |
                      +-----------------------------------+
```

---

## Live AWS Verification Benchmarks (`ap-southeast-2`)

| Verification Scenario | Observed Live Result |
|---|---|
| **Multi-AZ Scale-Out (`1 -> 2` nodes)** | CloudWatch `TargetTracking` (`50%` CPU) fired `ALARM`, launched a 2nd `t3.micro` in a separate AZ (`ap-southeast-2c` alongside `ap-southeast-2b`), pulled image from private ECR, and passed `/api/health` in **1m 47s** |
| **ALB Round-Robin Distribution** | Live `GET /api/telemetry` probes split **50% / 50%** across both healthy Multi-AZ nodes |
| **Stateful DB Crash & EBS Failover** | Terminated DB EC2 completely, confirmed `10 GiB gp3` EBS survived (`available`), launched replacement DB EC2 reusing the same private IP, remounted `/mnt/db-data` without formatting, and recovered HTTP `200` in **1m 50s** with **0 / 648 rows lost** |
| **Test Suite & Coverage** | Backend `pytest` **16/16 passed (83% coverage)**; Frontend `vitest` **2/2 passed**; Local Docker Compose E2E verified |

---

## Security & Cloud Engineering Highlights

- **Zero External Registry Accounts:** Builds a multi-stage `linux/amd64` container (`node:20-alpine` -> `python:3.12-slim`) and pushes to a private **Amazon ECR** repository (`AES256` encrypted, `scanOnPush=true`). Auto Scaling nodes authenticate automatically via an IAM Instance Profile (`AmazonEC2ContainerRegistryReadOnly`).
- **Zero Plaintext Secrets in EC2 User Data:** Database credentials are generated and stored in **AWS Systems Manager Parameter Store** (`SecureString`, Standard tier). Both DB and App EC2 instances retrieve them at boot via least-privilege IAM instance profiles rather than embedding secrets in IMDS user-data.
- **Containerized IMDSv2 Enforcement:** Launch Template enforces `HttpTokens=required` with `HttpPutResponseHopLimit=2` so FastAPI running inside Docker bridge networking reads real EC2 `instance-id` and `availability-zone` metadata securely.
- **Hardened Runtime Container:** Non-root `appuser`, immutable `/app` filesystem, `--read-only`, `--cap-drop=ALL`, `--security-opt=no-new-privileges:true`, `--pids-limit=128`, `--memory=512m`, `--no-server-header`, `openapi_url=None`, and strict HTTP security headers (`CSP`, `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`).
- **Least-Privilege Networking:** Chained Security Groups (`alb-sg :80` -> `app-sg :8000` -> `db-sg :5432`), zero inbound SSH port `22` (keyless AWS SSM Session Manager), and scoped `pg_hba.conf` (`scram-sha-256` restricted to the application DB, role, and VPC CIDR).
- **Resilient Database Recovery:** `db.py` executes parameterized queries via a thread-safe `psycopg2` connection pool that automatically resets stale connections during DB EC2 failover.

---

## Repository Structure

```text
StrataPulse/
├── .github/workflows/
│   └── ci.yml                  # Backend coverage gate, Vitest/Vite build, Bash lint, Docker build
├── backend/
│   ├── app/
│   │   ├── main.py             # FastAPI app, security headers, API routes, SPA static serving
│   │   ├── models.py           # Immutable Pydantic v2 request/response contracts
│   │   ├── db.py               # psycopg2 ThreadedConnectionPool, auto-migration, failover reset
│   │   ├── imds.py             # IMDSv2 session-token client with local fallback
│   │   └── chaos.py            # Non-blocking multiprocessing CPU stress controller
│   ├── tests/                  # pytest unit & API integration tests (>=80% coverage)
│   ├── requirements.txt
│   └── requirements-dev.txt
├── frontend/
│   ├── src/
│   │   ├── App.jsx
│   │   ├── api.js
│   │   ├── components/         # TopBar, KpiStrip, NodeDistribution, ChaosControl, RequestLogTable
│   │   └── __tests__/          # Vitest + React Testing Library specs
│   ├── package.json
│   ├── tailwind.config.js
│   └── vite.config.js
├── docker/
│   ├── Dockerfile              # Multi-stage node:20-alpine -> python:3.12-slim
│   └── docker-compose.yml      # Local PostgreSQL 17 + StrataPulse stack with health checks
├── infra/
│   ├── .env.deploy.example     # AWS profile, region, ECR repo, and SSM parameter config template
│   ├── 01-db-ebs-setup.sh      # Idempotent NVMe EBS detect, conditional ext4 format, fstab UUID, PG 17
│   ├── 02-app-userdata.sh      # Docker install, SSM secret pull, ECR login, hardened container launch
│   ├── 03-deploy-aws.sh        # End-to-end idempotent AWS CLI v2 provisioning & ALB health wait
│   ├── 04-teardown-aws.sh      # Full teardown with explicit persistent storage deletion guard
│   └── 05-ebs-failover-test.sh # Automated DB EC2 termination, replacement, EBS reattach & row check
├── docs/assets/
│   └── traffic-distribution.png
├── LICENSE
└── README.md
```

---

## API Reference

| Method & Path | Payload | Response | Description |
|---|---|---|---|
| `GET /api/health` | — | `200 {"status": "healthy", "db": "connected"}` (`503` on failure) | ALB Target Group health check (`SELECT 1`) |
| `GET /api/telemetry` | — | `200` JSON with `instance_id`, `az`, `cpu_percent`, `memory_percent`, `db_status`, `total_hits`, `hits_by_instance`, `recent_logs` | Reads IMDSv2 + `psutil`, logs hit in PostgreSQL, returns node share & last 10 rows |
| `POST /api/chaos/cpu` | `{"duration_seconds": 60, "intensity": 80}` | `200 {"status": "started", "duration_seconds": 60, "intensity": 80}` | Clamps inputs (`10..120s`, `10..100%`) and runs non-blocking CPU workers with overlap guard |

---

## Quickstart

### 1. Local Verification (Docker Compose)

```bash
docker compose -f docker/docker-compose.yml up --build -d
curl http://localhost:8000/api/health
curl http://localhost:8000/api/telemetry
```

Open `http://localhost:8000` in your browser, then tear down locally:

```bash
docker compose -f docker/docker-compose.yml down -v
```

### 2. Local Unit Tests

```bash
# Backend (pytest + coverage)
cd backend && python -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
PYTHONPATH=. .venv/bin/pytest -v --cov=app --cov-fail-under=80

# Frontend (Vitest + production build)
cd frontend && npm ci && npm test && npm run build
```

### 3. Deploy to AWS (CLI v2 + Private ECR)

Configure an AWS CLI profile (default: `stratapulse`, region `ap-southeast-2`), or copy and customize `infra/.env.deploy.example` to `infra/.env.deploy`:

```bash
aws sts get-caller-identity --profile stratapulse
bash infra/03-deploy-aws.sh
```

The script creates the ECR repo, builds and pushes the `linux/amd64` image, provisions SSM secrets, IAM roles/instance profiles, Security Groups, the 10 GB encrypted `gp3` EBS volume (`DeleteOnTermination=false`), Stateful DB EC2 (PostgreSQL 17), DLM snapshot policy, Launch Template, Target Group, ALB, and Auto Scaling Group (`Min=1, Desired=1, Max=3`), then waits until `/api/health` returns HTTP `200` and prints the live ALB URL.

### 4. Run Automated EBS Failover Test

```bash
bash infra/05-ebs-failover-test.sh
```

Terminates the DB EC2 instance, verifies the secondary EBS volume survives, launches a replacement instance in the same AZ reusing the private IP, reattaches the volume without formatting, and asserts `total_hits` after recovery is `>=` the pre-crash baseline.

### 5. Teardown (Zero Idle Burn)

```bash
# Prompts before deleting persistent EBS volume, snapshots, and ECR repository
bash infra/04-teardown-aws.sh

# Non-interactive full cleanup including storage and ECR
bash infra/04-teardown-aws.sh --delete-storage
```

---

## AWS Free Tier & Cost Guardrails

| Service | Configuration | Protection |
|---|---|---|
| EC2 | `t3.micro` | ASG `Max = 3` prevents runaway scale-out |
| EBS (`gp3`) | `10 GiB`, default `aws/ebs` KMS key | Default AWS-managed KMS key (\$0); no paid CMK |
| SSM Parameter Store | Standard `SecureString` | \$0 Standard tier (up to 10,000 parameters) |
| ECR | Single private repo (`AES256`, basic scan) | Deleted via `04-teardown-aws.sh --delete-storage` |
| ALB | Single internet-facing ALB | Deleted immediately after testing via `04-teardown-aws.sh` |

---

## License

Released under the [MIT License](LICENSE).

# Highly Available Drupal on AWS (DevOps end-to-end)

A Drupal 10 website that stays online when a server fails. Terraform builds the AWS infrastructure, Ansible configures the servers, GitHub Actions deploys changes with a manual approval step, and Prometheus, Grafana and CloudWatch monitor it.

Part of the Bincom DevOps / InfraCloud course final test.

![Architecture](docs/architecture.png)

## What it does

| Area | What is built |
|------|---------------|
| Network | VPC `10.0.0.0/16` in us-east-1, 2 Availability Zones, public / app / DB subnets, Internet Gateway, NAT Gateway, route tables, security groups |
| Compute | Auto Scaling Group (min 2, max 4) of Ubuntu servers behind an Application Load Balancer |
| Database | RDS MySQL 8 (`db.t3.micro`) in private DB subnets |
| Shared files | Amazon EFS mounted on every app server |
| Config management | Ansible roles: Apache, PHP 8.3, EFS mount, Drupal (Composer + Drush), node_exporter, CloudWatch agent, Prometheus + Grafana |
| CI/CD | GitHub Actions: validate, staging deploy, smoke test, manual approval, production deploy |
| Monitoring | Prometheus + Grafana (CPU, memory, network), CloudWatch Logs, 3 CloudWatch alarms with email alerts |
| HA / DR | Multi-AZ load balancing, auto-healing ASG, RDS snapshots and a tested restore |

## Repository layout

```
drupal-ha-devops/
├── terraform/          network, security groups, ALB, ASG, RDS, EFS, bastion,
│                       monitoring server, CloudWatch alarms, IAM for logs
├── ansible/            site.yml, monitoring.yml, roles/, dynamic AWS inventory
├── docker/             Dockerfile + docker-compose.yml (local Drupal + MySQL test)
├── .github/workflows/  ci.yml, deploy.yml
├── scripts/            run-ansible.sh (used by the pipeline)
├── monitoring/         Grafana dashboard exports
├── docs/               architecture.png, runbook.md, screenshots/
└── README.md
```

`k8s/` is reserved for the optional EKS part, which was not built.

## Prerequisites

| Item | Notes |
|------|-------|
| AWS account | Region `us-east-1`, billing alert set |
| IAM user | Access key with EC2, RDS, EFS, ELB, Auto Scaling, CloudWatch, SNS and IAM permissions |
| Tools | Terraform, Ansible (Linux or WSL), AWS CLI, Git |
| SSH key pair | Public key path set in `public_key_path` |
| GitHub | Repo with the secrets below and two environments |

## Deploy

**1. Terraform**

Create `terraform/terraform.tfvars` (never commit it):

```hcl
my_ip       = "<your public IP>/32"
db_password = "<strong password>"
alert_email = "<your email>"
```

```bash
export AWS_ACCESS_KEY_ID="..."
export AWS_SECRET_ACCESS_KEY="..."
export AWS_DEFAULT_REGION="us-east-1"

cd terraform
terraform init
terraform plan
terraform apply
```

Useful outputs: `alb_dns_name`, `bastion_ip`, `monitoring_ip`, `efs_id`, `rds_endpoint`.

**2. Ansible**

Private servers are reached through the bastion. Add to `~/.ssh/config`:

```
Host 10.0.*
  User ubuntu
  IdentityFile ~/.ssh/<your-key>.pem
  StrictHostKeyChecking no
  ProxyCommand ssh -W %h:%p -q -i ~/.ssh/<your-key>.pem -o StrictHostKeyChecking=no ubuntu@<bastion_ip>
```

Create `ansible/extra_vars.json` (git-ignored) with `efs_id`, `db_host`, `db_password`, `hash_salt` and `admin_password`, then:

```bash
cd ansible
ansible all -m ping
ansible-playbook site.yml -e @extra_vars.json
```

**3. Monitoring server**

```bash
cd ansible
ansible-playbook -i inventory/monitoring.ini monitoring.yml -e @monitoring_vars.json
```

Prometheus: `http://<monitoring_ip>:9090` · Grafana: `http://<monitoring_ip>:3000` (import dashboard `1860`).
Confirm the SNS subscription email so alarm emails reach you.

**4. Open the site**

`http://<alb_dns_name>` (HTTP only).

## CI/CD pipeline

```
push to main -> CI -> Deploy: staging (one server) -> smoke test (HTTP 200)
             -> manual approval (production environment) -> production (all servers)
```

| Workflow | What it does |
|----------|--------------|
| `ci.yml` | `terraform fmt` + `validate`, Ansible syntax check, `docker compose config` |
| `deploy.yml` | Opens the bastion for the runner's IP, runs Ansible on staging, smoke-tests the ALB, waits for approval, deploys to all servers, closes the bastion |

Required repository secrets: `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `SSH_PRIVATE_KEY`, `BASTION_IP`, `BASTION_SG_ID`, `ALB_DNS`, `EXTRA_VARS_JSON`.
Required environments: `staging` (no rules) and `production` (required reviewer).

## Monitoring and alerts

| Alarm | Fires when |
|-------|-----------|
| `drupal-ha-asg-cpu-high` | Average ASG CPU above 70% for 2 minutes |
| `drupal-ha-rds-connections-high` | More than 50 database connections |
| `drupal-ha-unhealthy-hosts` | Any web server fails the ALB health check |

Apache access and error logs go to CloudWatch Logs groups `/drupal-ha/apache-access` and `/drupal-ha/apache-error` (7-day retention). Alarms email you through SNS.

## High availability and disaster recovery

| Test | Result |
|------|--------|
| Self-heal: terminated one app server | The site kept answering from the other server and the ASG launched a replacement automatically |
| Backup: manual RDS snapshot | `drupal-ha-manual-snap-1` reached Available |
| Restore: new DB from that snapshot | Restored instance reached Available, then was deleted |

See [docs/runbook.md](docs/runbook.md) for the step-by-step procedures.

## Known limitations

| Limitation | Detail |
|------------|--------|
| RDS is single-AZ | The AWS free plan allows one RDS instance, so Multi-AZ is available through the `db_multi_az` variable but not enabled |
| Replacement servers need Ansible | A server launched by the ASG starts unconfigured; run `site.yml` to finish it (a pre-baked AMI would remove this step) |
| HTTP only | No TLS certificate or custom domain |
| IP-restricted admin access | SSH, Prometheus and Grafana only allow `my_ip`, which must be updated if the IP changes |
| EKS not built | The Kubernetes part of the test was optional and skipped |
| Short backup retention | Automated RDS backups are kept for 1 day |

## Screenshots

Saved in `docs/screenshots/`.

| File | Shows |
|------|-------|
| FT-05 / FT-06 | `terraform plan` and `apply` |
| FT-07 / FT-08 / FT-09 | ASG instances, healthy targets, RDS available |
| FT-10 / FT-12 | Application through the load balancer |
| FT-11a to FT-11f | Bastion, dynamic inventory, ping, Ansible recaps |
| FT-13 / FT-14 / FT-15 / FT-16 | Secrets and environments, CI success, approval gate, finished pipeline |
| FT-17 / FT-17b / FT-18 | Monitoring server, Prometheus targets, Grafana dashboard |
| FT-19 / FT-19b | CloudWatch alarms and the alert email |
| FT-20 / FT-20b | CloudWatch log groups and streams |
| FT-21 / FT-22b | RDS snapshot and restore test |
| FT-23 | Auto Scaling self-heal activity |

## Cost and cleanup

The full stack costs roughly **$0.14 per hour** while running (NAT, ALB, RDS, 4 EC2 instances). Destroy it when finished:

```bash
cd terraform
terraform destroy
```

Then delete manual snapshots, rotate or delete the IAM access keys, and remove extra IAM policies you added for the test.

## Security notes

- Secrets live only in GitHub Secrets and git-ignored files (`terraform.tfvars`, `extra_vars.json`, `*.pem`, `*.tfstate*`).
- The database and app servers sit in private subnets; the only public entry points are the ALB (port 80) and the bastion (port 22, locked to one IP).
- The pipeline opens the bastion's SSH port only for the runner's IP during a deploy, then closes it.

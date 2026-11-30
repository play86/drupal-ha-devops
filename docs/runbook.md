# Runbook: Highly Available Drupal on AWS

Step-by-step procedures for running and recovering the stack. Run commands from WSL/Linux with AWS keys exported (`aws sts get-caller-identity` must work). Use `export AWS_PAGER=""` to stop the CLI opening a pager.

| Folder | Use |
|--------|-----|
| `terraform/` | Terraform commands |
| `ansible/` | Ansible commands |

## 1. Quick health check

| # | Check | Command / place | Healthy |
|---|-------|-----------------|---------|
| 1 | Site loads | `http://<alb_dns_name>` | Drupal home page |
| 2 | Targets | EC2 > Target Groups > Targets | Both **healthy** |
| 3 | Servers reachable | `cd ansible && ansible all -m ping` | 2 x `pong` |
| 4 | Metrics | Prometheus, query `up` | All rows `1` |
| 5 | Database | `aws rds describe-db-instances --query "DBInstances[].[DBInstanceIdentifier,DBInstanceStatus]" --output text` | `available` |

Get the load balancer address: `cd terraform && terraform output -raw alb_dns_name`

## 2. Alarm response

| Alarm | Meaning | First actions |
|-------|---------|---------------|
| `drupal-ha-asg-cpu-high` | Average CPU above 70% | 1. Check the Grafana CPU panel. 2. Check ASG activity. 3. If load is real, add a server (command below). |
| `drupal-ha-rds-connections-high` | More than 50 DB connections | 1. Check Apache errors (below). 2. Restart Apache: `ansible all -b -m systemd -a "name=apache2 state=restarted"`. 3. Watch the alarm return to OK. |
| `drupal-ha-unhealthy-hosts` | A web server fails the ALB check | 1. Find the unhealthy target in Target Groups. 2. Check Apache errors (below). 3. Re-run `ansible-playbook site.yml -e @extra_vars.json`. |

Add a server temporarily (max is 4):

```bash
aws autoscaling set-desired-capacity --auto-scaling-group-name drupal-ha-asg --desired-capacity 3
```

Set it back to `2` afterwards.

Read the Apache error log on all servers:

```bash
cd ansible
ansible all -b -m shell -a "tail -20 /var/log/apache2/error.log"
```

To send a test alert: `aws cloudwatch set-alarm-state --alarm-name drupal-ha-asg-cpu-high --state-value ALARM --state-reason "Test"`

## 3. An app server dies (self-heal)

The Auto Scaling Group replaces failed servers automatically. The new server starts without Drupal, so finish it with Ansible.

| # | Action | Command |
|---|--------|---------|
| 1 | Confirm the replacement launched | EC2 > Auto Scaling Groups > `drupal-ha-asg` > Activity |
| 2 | Wait 2 to 3 minutes, then list servers | `cd ansible && ansible-inventory --graph` (2 private IPs) |
| 3 | Configure the new server | `ansible-playbook site.yml -e @extra_vars.json` |
| 4 | Refresh Prometheus targets | Rebuild `monitoring_vars.json` (below), then `ansible-playbook -i inventory/monitoring.ini monitoring.yml -e @monitoring_vars.json` |
| 5 | Confirm | Both targets **healthy**, Prometheus `up` all `1` |

Rebuild the target list:

```bash
APP_IPS=$(aws ec2 describe-instances \
  --filters "Name=tag:aws:autoscaling:groupName,Values=drupal-ha*" "Name=instance-state-name,Values=running" \
  --query "Reservations[].Instances[].PrivateIpAddress" --output json)
echo "{\"app_ips\": $APP_IPS}" > monitoring_vars.json
```

## 4. Database backup and restore

**Create a manual snapshot**

```bash
DB_ID=$(aws rds describe-db-instances --query "DBInstances[0].DBInstanceIdentifier" --output text)
aws rds create-db-snapshot --db-instance-identifier $DB_ID --db-snapshot-identifier drupal-ha-manual-snap-1
aws rds wait db-snapshot-available --db-snapshot-identifier drupal-ha-manual-snap-1
```

**Restore into a new instance**

```bash
SG_DB=$(aws ec2 describe-security-groups --filters "Name=group-name,Values=drupal-ha-db*" --query "SecurityGroups[0].GroupId" --output text)
SUBNET_GRP=$(aws rds describe-db-instances --db-instance-identifier drupal-ha-db --query "DBInstances[0].DBSubnetGroup.DBSubnetGroupName" --output text)
aws rds restore-db-instance-from-db-snapshot \
  --db-instance-identifier drupal-ha-restore-test \
  --db-snapshot-identifier drupal-ha-manual-snap-1 \
  --db-instance-class db.t3.micro \
  --db-subnet-group-name $SUBNET_GRP \
  --vpc-security-group-ids $SG_DB \
  --no-publicly-accessible
aws rds wait db-instance-available --db-instance-identifier drupal-ha-restore-test
```

| Note | Detail |
|------|--------|
| Free plan | Only one RDS instance is allowed, so delete other databases before a restore test |
| Test restores | Delete the test instance straight after: `aws rds delete-db-instance --db-instance-identifier drupal-ha-restore-test --skip-final-snapshot --delete-automated-backups` |
| Real recovery | Put the restored instance's endpoint in `db_host` in `extra_vars.json`, then run `ansible-playbook site.yml -e @extra_vars.json`. The restored instance is not managed by Terraform until imported. |

## 5. Pipeline operations

| Task | How |
|------|-----|
| Deploy a change | Push to `main`; CI runs, then Deploy; approve the `production` job |
| Run Deploy manually | Actions > Deploy > **Run workflow** |
| Old SSH rule left open on the bastion SG | EC2 > Security Groups > bastion SG > delete any port 22 rule that is not your own `/32` |
| `InvalidPermission.Duplicate` in the pipeline | Same fix as above, then **Re-run failed jobs** |
| Smoke test fails | Check the `ALB_DNS` secret (hostname only, no `http://`), then target health |

## 6. Changed IP addresses

| What changed | Update |
|--------------|--------|
| Your laptop's public IP | `my_ip` in `terraform.tfvars`, then `terraform apply` |
| Bastion IP (after a rebuild) | `~/.ssh/config`, GitHub secret `BASTION_IP`, and `BASTION_SG_ID` |
| ALB address (after a rebuild) | GitHub secret `ALB_DNS` |
| Monitoring IP (after a rebuild) | `ansible/inventory/monitoring.ini` (and re-import the Grafana dashboard) |

After a rebuild also confirm the new SNS subscription email.

## 7. Rebuild from scratch

| # | Action |
|---|--------|
| 1 | `cd terraform && terraform apply` |
| 2 | Update `~/.ssh/config` and the GitHub secrets (section 6) |
| 3 | Rebuild `extra_vars.json` |
| 4 | `cd ansible && ansible-playbook site.yml -e @extra_vars.json` |
| 5 | Rebuild `monitoring.ini` and `monitoring_vars.json`, run `monitoring.yml` |
| 6 | Re-import Grafana dashboard `1860`, confirm the SNS email |

The database starts empty after a rebuild, so Ansible reinstalls Drupal.

## 8. Shut down and clean up

| # | Action | Command |
|---|--------|---------|
| 1 | Delete extra databases and test instances | RDS console |
| 2 | Destroy the stack | `cd terraform && terraform destroy` |
| 3 | Delete manual snapshots | `aws rds delete-db-snapshot --db-snapshot-identifier drupal-ha-manual-snap-1` |
| 4 | Check nothing is left | Console: NAT gateway, ALB, RDS, EC2, Elastic IPs |
| 5 | Rotate or delete IAM access keys | IAM > Users > Security credentials |
| 6 | Remove extra policies added for the test | IAM > Users > Permissions |

## 9. Troubleshooting

| Symptom | Likely cause | Fix |
|---------|--------------|-----|
| `no such host` in WSL | DNS broken | `wsl --shutdown` in PowerShell, reopen; or set `nameserver 8.8.8.8` in `/etc/resolv.conf` |
| `InvalidClientTokenId` | Wrong, old or inactive AWS key | `unset` the AWS variables and export a valid key |
| SSH or Grafana times out | Your public IP changed | Update `my_ip`, `terraform apply` |
| `UNREACHABLE` in Ansible | Bastion IP wrong in `~/.ssh/config`, or servers still booting | Fix the IP, wait 2 to 3 minutes |
| `Permission denied (publickey)` | Wrong key path or key not matching the servers | Check `IdentityFile` and the key pair |
| ALB returns 502 or 503 | No healthy targets | Check target health and the Apache error log |
| `Duplicate variable declaration` | Same variable defined in two `.tf` files | Keep one definition |

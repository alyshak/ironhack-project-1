# Cats vs Dogs Voting App

Pick Cats or Dogs and see the total update on the Results page. Terraform creates three AWS servers, `deploy.sh` sets up the app, and systemd starts the services when the servers boot.

## How a vote travels

Voting page → Redis → Worker → PostgreSQL → Results page

The public web server hosts both pages and provides SSH access to the private worker and data servers.

```mermaid
flowchart LR
    Browser["Browser"]
    Terminal["Project terminal"]
    subgraph VPC["AWS VPC · 10.40.0.0/16"]
        subgraph Public["Public subnet · 10.40.1.0/24"]
            Vote["Voting app · HTTP 80"]
            Results["Results app · HTTP 8080"]
            Jump["Web server · SSH jump host"]
        end
        subgraph WorkerNet["Private worker subnet · 10.40.2.0/24"]
            WorkerSSH["Worker server · SSH"]
            Worker[".NET worker"]
        end
        subgraph DataNet["Private data subnet · 10.40.3.0/24"]
            DataSSH["Data server · SSH"]
            Redis["Redis · TCP 6379"]
            DB["PostgreSQL · TCP 5432"]
        end
    end
    Browser -->|Submit vote| Vote
    Browser -->|View totals| Results
    Vote -->|Queue vote| Redis
    Worker -->|Read queued vote| Redis
    Worker -->|Save vote| DB
    Results -->|Read totals| DB
    Terminal -.->|SSH 22 from approved IP| Jump
    Jump -.->|SSH 22| WorkerSSH
    Jump -.->|SSH 22| DataSSH
```

## Deploy on AWS

From the project folder, use Bash, OpenSSH, Terraform 1.10+, and AWS CLI credentials. The S3 bucket in `terraform/providers.tf` must exist and be accessible before you run `init`. Use a bucket you control if you deploy in a different account.

```bash
aws sts get-caller-identity
terraform -chdir=terraform init
terraform -chdir=terraform apply
```

For `my_ip_cidr`, enter your public IPv4 address with `/32` at the end. Review the plan before confirming. Terraform saves `votingapp.pem` in the project folder.

```bash
bash deploy.sh
```

Verify any new SSH fingerprint before accepting it. The script sets up data, worker, then web and prints both page URLs.

## Test a vote

Open Results and note the total. Cast one vote on the Voting page. Go back to Results and check that the total increased by one.

## SSH into a private server

From the project folder, run the command below. For the data server, replace `worker_private_ip` with `data_private_ip`.

```bash
web_ip=$(terraform -chdir=terraform output -raw web_public_ip)
worker_ip=$(terraform -chdir=terraform output -raw worker_private_ip)

ssh -i ./votingapp.pem -o IdentitiesOnly=yes \
  -o "ProxyCommand=ssh -i ./votingapp.pem -o IdentitiesOnly=yes -W %h:%p ubuntu@$web_ip" \
  "ubuntu@$worker_ip"
```

## Tear down after the demo

```bash
terraform -chdir=terraform destroy
terraform -chdir=terraform state list
bash ./verify-teardown.sh
```

Review the destroy plan before confirming. The state list should be empty, and the verifier should say `TEARDOWN VERIFIED`. The S3 backend is managed separately. Keep keys, passwords, and state out of Git.

# Hive Cluster Pool AWS Management Toolkit

A comprehensive set of tools for managing AWS resources used by Red Hat Hive cluster pools. This toolkit helps detect and clean up leaked resources, monitor capacity, and maintain cluster pool infrastructure.

## Features

- **Leaked Resource Detection**: Automatically find orphaned AWS resources from failed cluster deprovisions
- **Ghost Cluster Cleanup**: Remove Kubernetes ClusterDeployment objects with no backing infrastructure
- **VPC Health Monitoring**: Monitor subnet capacity, IP usage, and Elastic IP quotas
- **Multi-Region Support**: Scan and manage resources across multiple AWS regions
- **Parameterized Configuration**: Easy customization for different accounts and environments
- **Dry-Run Mode**: Preview changes before executing
- **Comprehensive Logging**: Detailed logs for all operations

## Table of Contents

- [Quick Start](#quick-start)
- [Installation](#installation)
- [Configuration](#configuration)
- [Tools](#tools)
- [Usage Examples](#usage-examples)
- [Documentation](#documentation)
- [Terraform](#terraform)
- [Contributing](#contributing)

## Quick Start

```bash
# 1. Clone the repository
cd /path/to/hive-cluster-management

# 2. Copy and configure environment
cp config.env.example config.env
# Edit config.env with your settings

# 3. Run a health check
./bin/check-vpc-health

# 4. Scan for leaked resources (dry-run)
./bin/check-leaked-resources --dry-run

# 5. Check for ghost clusters
./bin/cleanup-ghost-clusters --dry-run --min-age 90
```

## Installation

### Prerequisites

- **kubectl/oc**: Kubernetes CLI (for Hive cluster access)
- **aws-cli**: AWS Command Line Interface v2
- **jq**: JSON processor
- **bash**: Version 4.0 or higher
- **Access to Hive management cluster**: Kubeconfig with appropriate permissions

### Required Permissions

**You do NOT need cluster admin permissions!**

This toolkit works with limited, namespace-scoped permissions:

**AWS Permissions (Required)**:
- Administrator access to your AWS account
- Or provide credentials via environment variables

**Kubernetes Permissions (Required)**:
- Read access to your cluster claims namespace (e.g., `your-namespace`)
- Read access to AWS credentials secret
- List and delete cluster deployments in accessible namespaces
- Delete namespaces for your cluster deployments

**NOT Required**:
- ❌ Cluster admin role
- ❌ Cluster-wide resource listing
- ❌ Access to other users' resources

See [docs/reference/PERMISSIONS.md](docs/reference/PERMISSIONS.md) for detailed permission requirements and troubleshooting.

### Setup

1. **Clone the repository**:
   ```bash
   git clone <repository-url>
   cd hive-cluster-management
   ```

2. **Install dependencies**:
   ```bash
   # macOS
   brew install awscli jq kubernetes-cli

   # Linux (Ubuntu/Debian)
   apt-get install awscli jq kubectl

   # Verify installations
   aws --version
   jq --version
   kubectl version --client
   ```

3. **Configure your environment**:
   ```bash
   cp config.env.example config.env
   ```

   Edit `config.env` and set your values:
   ```bash
   # Essential settings
   KUBECONFIG="${HOME}/path/to/your/kubeconfig"
   ACCOUNT_ID="your-account-id"
   BASE_DOMAIN="your-account.example.com"
   AWS_PRIMARY_REGION="us-east-1"
   CLUSTER_CLAIMS_NAMESPACE="your-namespace"
   AWS_CREDENTIALS_SECRET="your-namespace-aws-creds"
   ```

4. **Make tools executable** (if not already):
   ```bash
   chmod +x bin/*
   chmod +x lib/common.sh
   ```

## Configuration

### Configuration File (`config.env`)

The `config.env` file centralizes all environment-specific settings:

| Variable | Description | Example |
|----------|-------------|---------|
| `ACCOUNT_ID` | Account identifier | `your-account-id` |
| `BASE_DOMAIN` | Cluster base domain | `your-account.example.com` |
| `AWS_PRIMARY_REGION` | Primary AWS region | `us-east-1` |
| `AWS_SECONDARY_REGION` | Secondary AWS region | `us-east-2` |
| `KUBECONFIG` | Path to kubeconfig | `${HOME}/path/to/kubeconfig` |
| `CLUSTER_CLAIMS_NAMESPACE` | Kubernetes namespace for claims | `your-namespace` |
| `AWS_CREDENTIALS_SECRET` | K8s secret with AWS creds | `your-namespace-aws-creds` |
| `VPC_ID` | Shared VPC ID (if using BYO-VPC) | `vpc-0123456789abcdef0` |
| `VPC_PRIVATE_SUBNET` | Private subnet ID | `subnet-0123456789abcdef0` |
| `EIP_QUOTA` | Elastic IP quota for region | `300` |

See `config.env.example` for all available options.

### AWS Credentials

The toolkit loads AWS credentials from a Kubernetes secret by default. The secret should contain:
- `aws_access_key_id` (base64 encoded)
- `aws_secret_access_key` (base64 encoded)

**If you don't have access to the Kubernetes secret**, you can provide credentials directly:

```bash
# Option 1: Environment variables (recommended)
export AWS_ACCESS_KEY_ID="your-access-key"
export AWS_SECRET_ACCESS_KEY="your-secret-key"

# Option 2: AWS CLI profile
export AWS_PROFILE="your-aws-profile"

# Tools will automatically use environment credentials if secret is not accessible
./bin/check-leaked-resources --dry-run
```

**Permission Note**: Reading the Kubernetes secret requires namespace-level access, not cluster admin.

## Tools

### `bin/check-leaked-resources`

Detect and optionally clean up leaked AWS resources from failed cluster deprovisions.

**Usage**:
```bash
# Dry-run scan of primary region
./bin/check-leaked-resources --dry-run

# Scan specific region
./bin/check-leaked-resources --region us-east-2 --dry-run

# Scan all configured regions
./bin/check-leaked-resources --all-regions --dry-run

# Actually cleanup leaked resources
./bin/check-leaked-resources --cleanup --region us-east-1
```

**Detects**:
- Orphaned VPCs (with kubernetes.io/cluster tags but no instances)
- Unassociated Elastic IPs
- NAT Gateways without active instances
- Estimated monthly cost of leaked resources

---

### `bin/cleanup-ghost-clusters`

Remove ClusterDeployment Kubernetes objects that have no corresponding AWS infrastructure.

**Usage**:
```bash
# Dry-run: Show clusters older than 1 year with no infrastructure
./bin/cleanup-ghost-clusters --dry-run --min-age 365

# Check only specific base domain
./bin/cleanup-ghost-clusters --dry-run --base-domain your-account.example.com

# Actually delete ghost clusters
./bin/cleanup-ghost-clusters --execute --min-age 365

# Conservative: Only very old clusters
./bin/cleanup-ghost-clusters --execute --min-age 1095  # 3 years
```

**Safety Features**:
- Verifies no EC2 instances exist
- Checks for VPCs and NAT Gateways
- Filters by base domain (only targets configured account)
- Respects minimum age threshold
- Dry-run by default

---

### `bin/check-vpc-health`

Monitor VPC subnet capacity, IP usage, and Elastic IP quotas.

**Usage**:
```bash
# Check default VPC/subnet from config
./bin/check-vpc-health

# Check specific subnet
./bin/check-vpc-health --subnet-id subnet-0123456789abcdef0

# Alert when usage exceeds 70%
./bin/check-vpc-health --alert-threshold 70

# Send email alerts
./bin/check-vpc-health --email admin@example.com --alert-threshold 80
```

**Checks**:
- Subnet IP address utilization
- Elastic IP quota usage
- Unassociated Elastic IPs
- Alerts when thresholds exceeded

## Usage Examples

### Daily Operations

**Morning Health Check**:
```bash
# Check VPC capacity
./bin/check-vpc-health

# Scan for new leaks
./bin/check-leaked-resources --dry-run
```

**Weekly Cleanup**:
```bash
# Find leaked resources in all regions
./bin/check-leaked-resources --all-regions --dry-run > weekly-leak-report.txt

# Clean up ghost clusters older than 90 days
./bin/cleanup-ghost-clusters --dry-run --min-age 90
```

**Monthly Audit**:
```bash
# Generate comprehensive reports
./bin/check-leaked-resources --all-regions --dry-run > monthly-leaks.log
./bin/cleanup-ghost-clusters --dry-run --min-age 30 > monthly-ghosts.log

# Review and execute cleanups as needed
./bin/check-leaked-resources --cleanup --region us-east-1
./bin/cleanup-ghost-clusters --execute --min-age 365
```

### Emergency Scenarios

**EIP Quota Critical (>90%)**:
```bash
# Find unassociated EIPs
./bin/check-leaked-resources --region us-east-1 --dry-run | grep "unassociated"

# Clean up leaked resources to free EIPs
./bin/check-leaked-resources --cleanup --region us-east-1

# Verify quota freed
./bin/check-vpc-health --region us-east-1
```

**Subnet Capacity Warning**:
```bash
# Check current subnet usage
./bin/check-vpc-health --subnet-id subnet-xxxxx

# Look for ghost clusters that can be cleaned
./bin/cleanup-ghost-clusters --dry-run --min-age 7

# Clean up to free IP addresses
./bin/cleanup-ghost-clusters --execute --min-age 30
```

## Documentation

- **[Guides](docs/guides/)**: Step-by-step operational guides
  - BYO-VPC Implementation
  - Ghost Cluster Cleanup
  - VPC IP Management

- **[Reports](docs/reports/)**: Historical analysis and cleanup reports
  - Leaked resources investigations
  - Cost analysis
  - Infrastructure audits

- **[Reference](docs/reference/)**: Technical reference documentation
  - Architecture decisions
  - Troubleshooting guides
  - API references

## Terraform

The `terraform/` directory contains Infrastructure as Code for creating shared VPCs:

```bash
cd terraform/sno-single-az-vpc

# Initialize Terraform
terraform init

# Plan changes
terraform plan

# Apply configuration
terraform apply

# Get VPC info
./vpc-info.sh
```

See [terraform/sno-single-az-vpc/README.md](terraform/sno-single-az-vpc/README.md) for details.

## Project Structure

```
hive-cluster-management/
├── bin/                        # Executable tools
│   ├── check-leaked-resources  # Detect leaked AWS resources
│   ├── cleanup-ghost-clusters  # Remove ghost cluster objects
│   └── check-vpc-health        # VPC capacity monitoring
├── lib/                        # Shared libraries
│   └── common.sh               # Common functions and config loading
├── scripts/                    # Legacy/transitional scripts
│   └── README.md               # Script documentation
├── archive/                    # Historical one-time scripts
├── terraform/                  # Infrastructure as Code
│   └── sno-single-az-vpc/      # Shared VPC configuration
├── docs/                       # Documentation
│   ├── guides/                 # How-to guides
│   ├── reports/                # Analysis reports
│   └── reference/              # Technical reference
├── config.env.example          # Configuration template
├── config.env                  # Your configuration (gitignored)
└── README.md                   # This file
```

## Common Workflows

### Setup for a New Team Member

1. Get access to Hive management cluster (kubeconfig)
2. Get AWS credentials secret name from team
3. Clone this repository
4. Copy `config.env.example` to `config.env`
5. Update `config.env` with your account details
6. Run `./bin/check-vpc-health` to verify setup

### Migrating to a Different Account

1. Update `config.env`:
   ```bash
   ACCOUNT_ID="new-account-id"
   BASE_DOMAIN="new-account.example.com"
   AWS_CREDENTIALS_SECRET="new-account-aws-creds"
   AWS_CREDENTIALS_NAMESPACE="new-namespace"
   ```
2. Verify configuration:
   ```bash
   ./bin/check-vpc-health
   ```
3. All tools will now target the new account

### Multi-Region Management

```bash
# Set regions in config.env
AWS_REGIONS="us-east-1,us-east-2,us-west-1"

# Scan all regions
./bin/check-leaked-resources --all-regions --dry-run

# Or specify per command
./bin/check-leaked-resources --region us-west-1 --dry-run
```

## Troubleshooting

### "Failed to load AWS credentials"

**Solution**:
1. **If you can't access the Kubernetes secret**, use environment variables:
   ```bash
   export AWS_ACCESS_KEY_ID="your-access-key-id"
   export AWS_SECRET_ACCESS_KEY="your-secret-access-key"
   ./bin/check-leaked-resources --dry-run
   ```

2. Verify secret exists (if using secret):
   ```bash
   kubectl --kubeconfig=$KUBECONFIG get secret $AWS_CREDENTIALS_SECRET \
     -n $AWS_CREDENTIALS_NAMESPACE
   ```

3. Check you have read permission to the secret
4. Verify config.env has correct secret name and namespace

### "Cannot connect to Kubernetes cluster"

**Solution**:
1. Check kubeconfig path: `export KUBECONFIG=~/path/to/your/kubeconfig`
2. Test namespace access (not cluster-info, which requires admin):
   ```bash
   kubectl get namespace $CLUSTER_CLAIMS_NAMESPACE
   ```
3. Verify you can access your namespace
4. Check API server is reachable: `kubectl version`

### "No clusters found for base domain"

**Solution**:
1. Verify `BASE_DOMAIN` in `config.env` matches your clusters
2. List clusters to see actual domains:
   ```bash
   kubectl get clusterdeployment.hive -A \
     -o jsonpath='{range .items[*]}{.spec.baseDomain}{"\n"}{end}' | sort -u
   ```

### "Cannot list cluster deployments across all namespaces"

**This is normal!** You don't have cluster-wide permissions, and you don't need them.

The tools will automatically:
1. Try to list across all namespaces (efficient if you have permissions)
2. Fall back to querying each namespace individually (works without cluster admin)
3. Only fail if you can't access any namespaces

**No action required** - tools handle limited permissions gracefully.

## Safety and Best Practices

1. **Always dry-run first**: All tools default to dry-run mode (must use `--execute` to modify)
2. **Start conservative**: Use higher age thresholds initially (e.g., 365 days)
3. **Review logs**: Check log files in `/tmp/hive-cluster-management/`
4. **Backup important data**: Export cluster lists before bulk operations
5. **Test on non-production first**: Validate on dev accounts before production
6. **Use base domain filtering**: Ensure you only target intended clusters
7. **Limited permissions**: Tools work without cluster admin - namespace access is sufficient

## Contributing

### Adding a New Tool

1. Create script in `bin/` directory
2. Source `lib/common.sh` for common functions
3. Use configuration from `config.env`
4. Include `--dry-run` and `--help` options
5. Add logging and error handling
6. Update this README with usage

### Reporting Issues

Please include:
- Tool name and command used
- Contents of your `config.env` (sanitized)
- Error messages and log files
- Expected vs. actual behavior

## License

Internal use - Red Hat

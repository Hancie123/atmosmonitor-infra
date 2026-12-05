# Remote state, required for CI/CD (GitHub Actions) so every run sees the same state.
# Initialise with:
#   terraform init \
#     -backend-config="bucket=<tfstate-bucket>" \
#     -backend-config="key=atmosmonitor-aws.tfstate" \
#     -backend-config="region=<region>" \
#     -backend-config="use_lockfile=true"
#
# For a quick local experiment you can delete this file and use local state instead.
terraform {
  backend "s3" {}
}

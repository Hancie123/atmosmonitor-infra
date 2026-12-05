# Remote state, required for CI/CD (GitHub Actions) so every run sees the same state.
# Initialise with:
#   terraform init \
#     -backend-config="resource_group_name=<tfstate-rg>" \
#     -backend-config="storage_account_name=<tfstate-account>" \
#     -backend-config="container_name=tfstate" \
#     -backend-config="key=atmosmonitor-azure.tfstate"
#
# For a quick local experiment you can delete this file and use local state instead.
terraform {
  backend "azurerm" {}
}

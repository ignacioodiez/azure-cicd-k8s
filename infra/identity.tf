data "azurerm_client_config" "current" {}

# Identidad que usará GitHub Actions (sin secretos, vía OIDC)
resource "azurerm_user_assigned_identity" "github" {
  name                = "id-github-actions"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
}

# Confía en tokens de GitHub, pero solo de la rama main de tu repo
resource "azurerm_federated_identity_credential" "github_main" {
  name                = "github-main"
  resource_group_name = azurerm_resource_group.main.name
  parent_id           = azurerm_user_assigned_identity.github.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = "repo:ignacioodiez/azure-cicd-k8s:ref:refs/heads/main"
}

# Puede subir imágenes al ACR
resource "azurerm_role_assignment" "github_acr_push" {
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  role_definition_name             = "AcrPush"
  scope                            = azurerm_container_registry.acr.id
  skip_service_principal_aad_check = true
}

# Puede sacar el kubeconfig del AKS
resource "azurerm_role_assignment" "github_aks_user" {
  principal_id                     = azurerm_user_assigned_identity.github.principal_id
  role_definition_name             = "Azure Kubernetes Service Cluster User Role"
  scope                            = azurerm_kubernetes_cluster.aks.id
  skip_service_principal_aad_check = true
}
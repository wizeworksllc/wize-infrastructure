# Disposable ItsaDemo trials only. The Studio release has no authority to
# raise this limit. Reserve the four regional Spot cores for one cold start.
resource "azurerm_kubernetes_cluster_node_pool" "itsademo_recording" {
  name                  = "recspot"
  kubernetes_cluster_id = azurerm_kubernetes_cluster.main.id
  vnet_subnet_id        = azurerm_subnet.aks.id
  mode                  = "User"
  os_type               = "Linux"
  os_sku                = "AzureLinux"
  workload_runtime      = "KataVmIsolation"
  vm_size               = "Standard_D4ads_v7"
  os_disk_type          = "Ephemeral"
  os_disk_size_gb       = 220
  priority              = "Spot"
  spot_max_price        = 0.06
  eviction_policy       = "Delete"
  auto_scaling_enabled  = true
  min_count             = 0
  max_count             = 1
  node_count            = 0

  node_labels = {
    "kubernetes.azure.com/scalesetpriority" = "spot"
  }
  node_taints = [
    "kubernetes.azure.com/scalesetpriority=spot:NoSchedule",
    "itsademo.app/workload=browser:NoSchedule",
  ]

  # A release during a take must leave the autoscaler's live count alone.
  lifecycle {
    ignore_changes = [node_count]
    precondition {
      condition     = var.itsademo_enabled && !var.itsademo_recorder_enabled
      error_message = "Use the AKS trial only with ItsaDemo enabled and the Container Apps recorder disabled."
    }
  }

  tags = local.tags
}

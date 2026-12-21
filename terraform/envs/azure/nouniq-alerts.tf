# ---------------------------------------------------------------------------
# NounIQ: who hears it when NounIQ stops.
#
# Two kinds of alert, one inbox:
#   outside   Azure opens https://nouniq.com/api/status from two cities. The
#             answer says "works" only when the site, the database AND the worker
#             (mail, timers) are fine. So one check covers all three.
#   database  The three values that stop a small Burstable server.
#
# The checks run outside this cluster on purpose. WizeLens runs inside it, so it
# goes down together with NounIQ when the cluster goes down.
#
# COST: about $5 a month. An outside check costs $0.00056. Two cities, each 10
# minutes, make 8,640 checks a month. The first 10 metric alerts and 1,000
# emails are free.
# ---------------------------------------------------------------------------

variable "nouniq_alert_email" {
  description = "The inbox that gets NounIQ's alerts. Not an address on a server of ours: mail for nouniq.com goes to Google."
  type        = string
  default     = "support@nouniq.com"
}

resource "azurerm_monitor_action_group" "nouniq" {
  count               = local.nouniq_count
  name                = "ag-nouniq-${var.environment}"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "nouniq"
  tags                = local.nouniq_tags

  email_receiver {
    name                    = "operators"
    email_address           = var.nouniq_alert_email
    use_common_alert_schema = true
  }
}

# The outside checks need an Application Insights resource to keep their answers.
# NounIQ sends nothing else to it: no page views and nothing about a visitor.
resource "azurerm_log_analytics_workspace" "nouniq" {
  count               = local.nouniq_count
  name                = "log-nouniq-${var.environment}-${local.loc}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 0.1
  tags                = local.nouniq_tags
}

resource "azurerm_application_insights" "nouniq" {
  count               = local.nouniq_count
  name                = "appi-nouniq-${var.environment}-${local.loc}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  workspace_id        = azurerm_log_analytics_workspace.nouniq[0].id
  application_type    = "web"
  tags                = local.nouniq_tags
}

resource "azurerm_application_insights_standard_web_test" "nouniq" {
  count                   = local.nouniq_count
  name                    = "nouniq-works"
  location                = azurerm_resource_group.main.location
  resource_group_name     = azurerm_resource_group.main.name
  application_insights_id = azurerm_application_insights.nouniq[0].id
  description             = "The site, the database and the worker of NounIQ."
  enabled                 = true
  frequency               = 600
  timeout                 = 30
  retry_enabled           = true
  geo_locations           = ["us-il-ch1-azr", "us-va-ash-azr"] # Chicago and Virginia
  tags                    = local.nouniq_tags

  request {
    url                              = "https://nouniq.com/api/status"
    parse_dependent_requests_enabled = false
  }

  validation_rules {
    expected_status_code        = 200
    ssl_check_enabled           = true
    ssl_cert_remaining_lifetime = 7

    content {
      content_match      = "\"works\":true"
      pass_if_text_found = true
    }
  }
}

resource "azurerm_monitor_metric_alert" "nouniq_works" {
  count               = local.nouniq_count
  name                = "nouniq-does-not-work"
  resource_group_name = azurerm_resource_group.main.name
  description         = "nouniq.com does not answer, or its database or worker stopped. Open https://nouniq.com/status, then runbook 18."
  severity            = 0
  frequency           = "PT5M"
  window_size         = "PT15M"
  scopes              = [azurerm_application_insights_standard_web_test.nouniq[0].id, azurerm_application_insights.nouniq[0].id]
  tags                = local.nouniq_tags

  # Both cities must fail. One city alone is a problem of the internet, not of NounIQ.
  application_insights_web_test_location_availability_criteria {
    web_test_id           = azurerm_application_insights_standard_web_test.nouniq[0].id
    component_id          = azurerm_application_insights.nouniq[0].id
    failed_location_count = 2
  }

  action {
    action_group_id = azurerm_monitor_action_group.nouniq[0].id
  }
}

locals {
  # Seen on 2026-12-21: disk 13%, memory 51-79%, credits 78-316.
  # Memory has no alert: this small server is near 80% on a good day.
  nouniq_database_alerts = {
    stopped = {
      metric = "is_db_alive", aggregation = "Maximum", operator = "LessThan", threshold = 1, severity = 0, window = "PT5M"
      words  = "The NounIQ database does not answer."
    }
    disk = {
      metric = "storage_percent", aggregation = "Average", operator = "GreaterThan", threshold = 80, severity = 2, window = "PT1H"
      words  = "The NounIQ database disk is 80% full. A full disk makes the database read-only. Raise postgres_storage_mb."
    }
    # A Burstable server saves credits when it is quiet. With no credits left it is very slow.
    credits = {
      metric = "cpu_credits_remaining", aggregation = "Average", operator = "LessThan", threshold = 30, severity = 2, window = "PT30M"
      words  = "The NounIQ database has almost no CPU credits left. Soon it is slow. Give it a larger size if this comes back."
    }
  }
}

resource "azurerm_monitor_metric_alert" "nouniq_database" {
  for_each            = var.nouniq_enabled ? local.nouniq_database_alerts : {}
  name                = "nouniq-database-${each.key}"
  resource_group_name = azurerm_resource_group.main.name
  description         = each.value.words
  severity            = each.value.severity
  frequency           = "PT5M"
  window_size         = each.value.window
  scopes              = [azurerm_postgresql_flexible_server.nouniq[0].id]
  tags                = local.nouniq_tags

  criteria {
    metric_namespace = "Microsoft.DBforPostgreSQL/flexibleServers"
    metric_name      = each.value.metric
    aggregation      = each.value.aggregation
    operator         = each.value.operator
    threshold        = each.value.threshold
  }

  action {
    action_group_id = azurerm_monitor_action_group.nouniq[0].id
  }
}

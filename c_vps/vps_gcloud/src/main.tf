# GCP Infrastructure — data-driven from terraform.json
# All values live in terraform.json; this file is a pure template.

locals {
  config = jsondecode(file("${path.module}/terraform.json"))
  # Index instances by name for resource addressing
  instances_with_static_ip = { for i in local.config.instances : i.name => i if i.static_ip_name != null }
  instances_with_gpu       = { for i in local.config.instances : i.name => i if i.gpu != null }
  # Cloud Run (serverless containers): terraform.json cloud_run_services is the fleet registry. Only entries with
  # managed = true become resources; the rest are declarations (state declared / live-unmanaged) read by the UI and
  # the migration plan. A live-unmanaged service must be imported before managed flips to true.
  # A managed service whose secret_env names a Secret Manager secret with no synced value is held back (listed in the
  # cloud_run_skipped_missing_secrets output) instead of failing the whole apply on a version-less secret.
  cloud_run_secret_sources   = try(local.config.cloud_run_secret_sources, {})
  cloud_run_secrets_with_val = nonsensitive(toset([for k, v in var.cloud_run_secret_values : k if v != ""]))
  cloud_run_secrets_wanted   = toset(flatten([for s in try(local.config.cloud_run_services, []) : values(try(s.secret_env, {})) if try(s.managed, false)]))
  cloud_run = { for s in try(local.config.cloud_run_services, []) : s.name => s
    if try(s.managed, false) && alltrue([for sec in values(try(s.secret_env, {})) : contains(local.cloud_run_secrets_with_val, sec)])
  }
  cloud_run_skipped = [for s in try(local.config.cloud_run_services, []) : s.name
    if try(s.managed, false) && !alltrue([for sec in values(try(s.secret_env, {})) : contains(local.cloud_run_secrets_with_val, sec)])
  ]
  cloud_run_buckets  = { for v in flatten([for s in values(local.cloud_run) : try(s.volumes, [])]) : v.bucket => v if try(v.create_bucket, true) }
  cloud_run_registry = try(local.config.cloud_run_registry, null)
}

# =============================================================================
# Provider
# =============================================================================

terraform {
  required_providers {
    # #2066: 6.x for google_cloud_run_v2_service.invoker_iam_disabled (5.x reset it on every update: agy 403).
    # Exact pin; the lock entry is written by init in CI.
    google = {
      source  = "hashicorp/google"
      version = "6.50.0"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = "~> 5.0"
    }
  }
}

provider "google" {
  project = local.config.provider.project_id
  region  = local.config.provider.region
  zone    = local.config.provider.zone
  # 6.x would add a goog-terraform-provisioned label to new resources; keep labels exactly as declared.
  add_terraform_attribution_label = false
}

provider "google-beta" {
  project = local.config.provider.project_id
  region  = local.config.provider.region
  zone    = local.config.provider.zone
}

variable "ssh_public_key" {
  description = "SSH public key for diego user"
  type        = string
  # Set via: TF_VAR_ssh_public_key=$(cat ~/git/cloud-vault/A0_keys/ssh/google_compute_engine.pub)
  # Or via build.sh which reads from vault automatically
}

variable "cloud_run_secret_values" {
  description = "Secret Manager secret name -> value, built in CI ONLY from the decrypted vault env by cloud-ship-terraform-deploy-apply.sh using terraform.json cloud_run_secret_sources (secret name -> vault key). Never printed; lives only in the sops-encrypted state."
  type        = map(string)
  sensitive   = true
  default     = {}
}

variable "gpu_embed_bearer_token" {
  description = "Bearer token the GPU-embed VM's Caddy proxy requires on /v1/embeddings (see startup-gpu-embed.sh). Only reaches instances with a `gpu` block in terraform.json. Set via ship-terraform.yml TF_VAR_gpu_embed_bearer_token <- secrets.GPU_EMBED_BEARER_TOKEN; empty default keeps non-GPU applies working with no secret configured."
  type        = string
  sensitive   = true
  default     = ""
}

# =============================================================================
# VPC Network
# =============================================================================

resource "google_compute_network" "main" {
  name                    = local.config.network.name
  description             = local.config.network.description
  auto_create_subnetworks = local.config.network.auto_create_subnetworks

  lifecycle {
    prevent_destroy = true
  }
}

# =============================================================================
# Firewall Rules — all from terraform.json
# NOTE: default-allow-icmp, default-allow-internal, default-allow-rdp,
#       default-allow-ssh are GCP auto-created defaults — NOT managed here.
# =============================================================================

resource "google_compute_firewall" "rules" {
  for_each = { for r in local.config.firewall_rules : r.name => r }

  name    = each.value.name
  network = google_compute_network.main.name

  allow {
    protocol = each.value.protocol
    ports    = each.value.ports
  }

  source_ranges = [each.value.source]
  target_tags   = length(each.value.tags) > 0 ? each.value.tags : null
  description   = each.value.description
}

# =============================================================================
# Static IPs
# =============================================================================

resource "google_compute_address" "ips" {
  for_each = { for ip in local.config.static_ips : ip.name => ip }

  name   = each.value.name
  region = each.value.region
}

# =============================================================================
# Compute Instances — all from terraform.json
# =============================================================================

resource "google_compute_instance" "vms" {
  for_each = { for i in local.config.instances : i.name => i }

  name         = each.value.name
  machine_type = each.value.machine_type
  # A machine_type change (gcp-proxy e2-micro -> e2-small, #1989) is an in-place stop/resize/start; without
  # this flag the provider refuses the update instead of resizing the instance.
  allow_stopping_for_update = true
  # Per-instance zone override (terraform.json instances[*].zone), falling back
  # to the provider default. Needed for GPU instances: GPU capacity is a per-ZONE
  # stockout ("does not have enough resources available", us-central1-a,
  # 2026-09-03 apply) while the NVIDIA_*_GPUS quotas are REGIONAL (T4 was out in every us-central1 zone), so moving the
  # GPU VM to a sibling zone is the fix and the rest of the fleet stays put.
  zone         = try(each.value.zone, local.config.provider.zone)
  tags         = each.value.tags

  boot_disk {
    initialize_params {
      image = each.value.image
      size  = each.value.disk_size_gb
      type  = each.value.disk_type
    }
  }

  dynamic "guest_accelerator" {
    for_each = each.value.gpu != null ? [each.value.gpu] : []
    content {
      type  = guest_accelerator.value.type
      count = guest_accelerator.value.count
    }
  }

  network_interface {
    network = google_compute_network.main.name

    access_config {
      nat_ip = each.value.static_ip_name != null ? google_compute_address.ips[each.value.static_ip_name].address : null
    }
  }

  # GPU instances (declared via terraform.json instances[*].gpu) run a
  # dedicated startup script — ollama + Caddy bearer-auth proxy, no HM/mesh —
  # instead of bootstrap.sh's home-manager-fleet prep. See startup-gpu-embed.sh
  # header. The bearer token is metadata-only on GPU instances so a non-GPU
  # apply with the var unset never writes a stray key onto e.g. gcp-proxy.
  metadata = merge(
    {
      ssh-keys       = "diego:${var.ssh_public_key}"
      startup-script = each.value.gpu != null ? file("${path.module}/startup-gpu-embed.sh") : file("${path.module}/bootstrap.sh")
    },
    each.value.gpu != null ? { embed-bearer-token = var.gpu_embed_bearer_token } : {}
  )

  scheduling {
    preemptible                 = each.value.preemptible
    automatic_restart           = each.value.automatic_restart
    on_host_maintenance         = each.value.on_host_maintenance
    instance_termination_action = each.value.preemptible ? "STOP" : null
  }

  service_account {
    email  = local.config.service_account.email
    scopes = each.value.scopes
  }

  lifecycle {
    # Data-driven from terraform.json[instances[*].ignore_changes].
    # Static-list constraint of Terraform: include all candidates, conditionally
    # treated as no-op if not in JSON list.
    ignore_changes = [boot_disk]
  }
}

# =============================================================================
# Cloud Run services (terraform.json cloud_run_services, managed = true only)
# =============================================================================

# Remote Artifact Registry repo proxying ghcr.io, so Cloud Run pulls the fleet's GHCR images (amd64 manifests).
resource "google_artifact_registry_repository" "ghcr_remote" {
  count         = local.cloud_run_registry != null && length(local.cloud_run) > 0 ? 1 : 0
  location      = local.cloud_run_registry.region
  repository_id = local.cloud_run_registry.repository_id
  format        = "DOCKER"
  mode          = "REMOTE_REPOSITORY"
  description   = local.cloud_run_registry.description
  remote_repository_config {
    docker_repository {
      custom_repository {
        uri = local.cloud_run_registry.upstream
      }
    }
  }
  # #2063 free tier (0.5 GB): the cache keeps the newest versions, older cached versions are dropped (re-pullable from ghcr.io).
  cleanup_policy_dry_run = false
  dynamic "cleanup_policies" {
    for_each = try(local.cloud_run_registry.cleanup, null) == null ? [] : [local.cloud_run_registry.cleanup]
    content {
      id     = "keep-recent"
      action = "KEEP"
      most_recent_versions {
        keep_count = cleanup_policies.value.keep_recent
      }
    }
  }
  dynamic "cleanup_policies" {
    for_each = try(local.cloud_run_registry.cleanup, null) == null ? [] : [local.cloud_run_registry.cleanup]
    content {
      id     = "delete-old"
      action = "DELETE"
      condition {
        older_than = "${cleanup_policies.value.delete_older_than_days * 86400}s"
      }
    }
  }
}

resource "google_storage_bucket" "cloud_run_volumes" {
  for_each                    = local.cloud_run_buckets
  name                        = each.key
  location                    = upper(local.config.provider.region)
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  # #2063: a volume may declare soft_delete_retention_s (0 = off) so gcsfuse rewrites do not pile up billed soft-deleted copies.
  dynamic "soft_delete_policy" {
    for_each = try(each.value.soft_delete_retention_s, null) == null ? [] : [each.value.soft_delete_retention_s]
    content {
      retention_duration_seconds = soft_delete_policy.value
    }
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "google_cloud_run_v2_service" "svc" {
  for_each = local.cloud_run
  name     = each.key
  location = each.value.region
  ingress  = try(each.value.ingress, "INGRESS_TRAFFIC_ALL")
  # #2066: invoker=public opens the service with the invoker IAM check off (the org policy refuses allUsers).
  invoker_iam_disabled = try(each.value.invoker, "iam") == "public" && try(each.value.public_binding, "") != "allUsers"

  template {
    execution_environment            = try(each.value.execution_environment, "EXECUTION_ENVIRONMENT_GEN2")
    session_affinity                 = try(each.value.session_affinity, false)
    timeout                          = "${try(each.value.timeout_s, 300)}s"
    max_instance_request_concurrency = try(each.value.concurrency, 80)
    service_account                  = try(each.value.service_account, null)

    scaling {
      min_instance_count = try(each.value.min_instances, 0)
      max_instance_count = try(each.value.max_instances, 1)
    }

    containers {
      image = each.value.image
      ports {
        container_port = each.value.port
      }
      resources {
        limits            = { cpu = each.value.cpu, memory = each.value.memory }
        cpu_idle          = try(each.value.cpu_throttling, true)
        startup_cpu_boost = try(each.value.startup_cpu_boost, false)
      }
      # #1686: optional HTTP startup probe (CPU is fully allocated during startup even with cpu_throttling on, so a
      # slow model load finishes before the first request instead of being starved between requests).
      dynamic "startup_probe" {
        for_each = try(each.value.startup_probe, null) == null ? [] : [each.value.startup_probe]
        content {
          initial_delay_seconds = try(startup_probe.value.initial_delay_s, 0)
          period_seconds        = try(startup_probe.value.period_s, 10)
          timeout_seconds       = try(startup_probe.value.timeout_s, 5)
          failure_threshold     = try(startup_probe.value.failure_threshold, 3)
          http_get {
            path = startup_probe.value.path
          }
        }
      }
      dynamic "env" {
        for_each = try(each.value.env, {})
        content {
          name  = env.key
          value = env.value
        }
      }
      # Secrets by Secret Manager NAME only; values never live in this repo.
      dynamic "env" {
        for_each = try(each.value.secret_env, {})
        content {
          name = env.key
          value_source {
            secret_key_ref {
              secret  = env.value
              version = "latest"
            }
          }
        }
      }
      dynamic "volume_mounts" {
        for_each = try(each.value.volumes, [])
        content {
          name       = volume_mounts.value.name
          mount_path = volume_mounts.value.mount_path
        }
      }
    }

    dynamic "volumes" {
      for_each = try(each.value.volumes, [])
      content {
        name = volumes.value.name
        gcs {
          bucket    = volumes.value.bucket
          read_only = try(volumes.value.read_only, false)
        }
      }
    }
  }

  depends_on = [google_storage_bucket.cloud_run_volumes, google_secret_manager_secret_version.cloud_run, google_secret_manager_secret_iam_member.cloud_run_accessor]

  # #2066 provider 6.x: the service-level scaling block (API defaults 0/0, the fleet scales per revision in
  # template.scaling) and the client/client_version stamps of the last gcloud caller would otherwise show as
  # in-place changes on every service (held plan, run 49217032819).
  lifecycle {
    ignore_changes = [scaling, client, client_version]
  }
}

# Secret Manager API (#1686): enabled declaratively; free tier covers the handful of secrets used here.
resource "google_project_service" "secretmanager" {
  count              = length(local.cloud_run_secrets_wanted) > 0 ? 1 : 0
  service            = "secretmanager.googleapis.com"
  disable_on_destroy = false
}

# Secret Manager: names from terraform.json secret_env, values from the vault via TF_VAR_cloud_run_secret_values.
resource "google_secret_manager_secret" "cloud_run" {
  for_each  = { for n in local.cloud_run_secrets_wanted : n => n if contains(local.cloud_run_secrets_with_val, n) }
  secret_id = each.key
  replication {
    auto {}
  }
  depends_on = [google_project_service.secretmanager]
}

resource "google_secret_manager_secret_version" "cloud_run" {
  for_each    = google_secret_manager_secret.cloud_run
  secret      = each.value.id
  secret_data = var.cloud_run_secret_values[each.key]
}

# Runtime identity of every managed service (its own service_account, else the project's default compute SA).
resource "google_secret_manager_secret_iam_member" "cloud_run_accessor" {
  for_each = merge([
    for sname, s in local.cloud_run : {
      for sec in values(try(s.secret_env, {})) : "${sname}/${sec}" => { secret = sec, sa = try(s.service_account, local.config.service_account.email) }
    }
  ]...)
  secret_id = google_secret_manager_secret.cloud_run[each.value.secret].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${each.value.sa}"
}

# Public invoker only where the entry says so (the app gates itself, e.g. oauth2-proxy); otherwise IAM-only.
# #2066: the organization's domain-restricted-sharing policy refuses allUsers (run 49207606541, HTTP 400), so an
# invoker=public service is opened by disabling its invoker IAM check instead (ship-terraform step "Cloud Run public
# invoker", gcloud --no-invoker-iam-check after every apply: provider ~> 5.0 has no invoker_iam_disabled and resets it
# on each service update). The allUsers binding stays only for an entry that sets public_binding = "allUsers".
resource "google_cloud_run_v2_service_iam_member" "public_invoker" {
  for_each = { for k, s in local.cloud_run : k => s if try(s.invoker, "iam") == "public" && try(s.public_binding, "") == "allUsers" }
  name     = google_cloud_run_v2_service.svc[each.key].name
  location = google_cloud_run_v2_service.svc[each.key].location
  role     = "roles/run.invoker"
  member   = "allUsers"
}

# IAM-only services: the gcp-proxy VM service account may invoke them. The token-minting bridge on gcp-proxy
# fetches an ID token from the metadata server (no key) and sends it as X-Serverless-Authorization.
resource "google_cloud_run_v2_service_iam_member" "vm_invoker" {
  for_each = { for k, s in local.cloud_run : k => s if try(s.invoker, "iam") == "iam" }
  name     = google_cloud_run_v2_service.svc[each.key].name
  location = google_cloud_run_v2_service.svc[each.key].location
  role     = "roles/run.invoker"
  member   = "serviceAccount:${local.config.service_account.email}"
}

# =============================================================================
# Budget Alerts
# =============================================================================

resource "google_billing_budget" "main" {
  provider        = google-beta
  billing_account = local.config.budget.billing_account
  display_name    = local.config.budget.display_name

  budget_filter {
    projects = ["projects/${try(local.config.provider.project_number, local.config.provider.project_id)}"]  # #2063 the API stores the number; the id form was a perpetual diff
  }

  amount {
    specified_amount {
      currency_code = local.config.budget.currency
      units         = tostring(local.config.budget.amount)
    }
  }

  dynamic "threshold_rules" {
    for_each = local.config.budget.thresholds
    content {
      threshold_percent = threshold_rules.value
    }
  }
}

# #2063 second budget, add-only: alerts from 0.10 EUR so spend outside the free tier is seen at once.
resource "google_billing_budget" "free_tier" {
  count           = try(local.config.budget_free_tier, null) == null ? 0 : 1
  provider        = google-beta
  billing_account = local.config.budget.billing_account
  display_name    = local.config.budget_free_tier.display_name

  budget_filter {
    projects = ["projects/${try(local.config.provider.project_number, local.config.provider.project_id)}"]  # #2063 the API stores the number; the id form was a perpetual diff
  }

  amount {
    specified_amount {
      currency_code = local.config.budget_free_tier.currency
      units         = tostring(local.config.budget_free_tier.amount)
    }
  }

  dynamic "threshold_rules" {
    for_each = local.config.budget_free_tier.thresholds
    content {
      threshold_percent = threshold_rules.value
    }
  }
}

# #2063 standard Artifact Registry repos, adopted by import.sh only to carry cleanup policies (terraform.json
# artifact_registry_repos). prevent_destroy: a repo and its images are never deleted by terraform.
resource "google_artifact_registry_repository" "standard" {
  for_each      = { for r in try(local.config.artifact_registry_repos, []) : r.repository_id => r }
  location      = each.value.region
  repository_id = each.key
  format        = "DOCKER"
  mode          = "STANDARD_REPOSITORY"
  description   = each.value.description
  cleanup_policy_dry_run = false
  dynamic "cleanup_policies" {
    for_each = try(each.value.cleanup, null) == null ? [] : [each.value.cleanup]
    content {
      id     = "keep-recent"
      action = "KEEP"
      most_recent_versions {
        keep_count = cleanup_policies.value.keep_recent
      }
    }
  }
  dynamic "cleanup_policies" {
    for_each = try(each.value.cleanup, null) == null ? [] : [each.value.cleanup]
    content {
      id     = "delete-old"
      action = "DELETE"
      condition {
        older_than = "${cleanup_policies.value.delete_older_than_days * 86400}s"
      }
    }
  }
  lifecycle {
    prevent_destroy = true
  }
}

# =============================================================================
# Owner-approved removals (#2063, terraform.json .absent)
# =============================================================================
# phase=adopt: import.sh imports the live object here; the config mirrors the
# live values, so that apply changes nothing. phase=deleted: the key leaves the
# for_each and the next apply destroys the object. Two applies, both through
# ship-terraform; the terraform.json entry stays as the record.

locals {
  absent_budgets = { for b in try(local.config.absent.budgets, []) : b.id => b if b.phase == "adopt" }
  absent_iam     = { for m in try(local.config.absent.iam_members, []) : "${m.role} ${m.member}" => m if m.phase == "adopt" }
  absent_apis    = { for a in try(local.config.absent.apis, []) : a.service => a if a.phase == "adopt" }
  absent_fw      = { for f in try(local.config.absent.firewalls, []) : f.name => f if f.phase == "adopt" }
}

resource "google_billing_budget" "absent" {
  for_each        = local.absent_budgets
  provider        = google-beta
  billing_account = local.config.budget.billing_account
  display_name    = each.value.display_name

  budget_filter {
    projects = ["projects/${try(local.config.provider.project_number, local.config.provider.project_id)}"]
  }

  amount {
    specified_amount {
      currency_code = each.value.currency
      units         = tostring(each.value.amount)
    }
  }

  dynamic "threshold_rules" {
    for_each = each.value.thresholds
    content {
      threshold_percent = threshold_rules.value
    }
  }
}

# Destroy = disable the API. disable_dependent_services stays false: if another enabled API depends on it,
# the apply fails loudly instead of silently turning that one off too.
resource "google_project_service" "absent" {
  for_each                   = local.absent_apis
  project                    = local.config.provider.project_id
  service                    = each.key
  disable_on_destroy         = true
  disable_dependent_services = false
}

# Mirrors the live rule while phase=adopt; phase=deleted destroys it (closes the port).
resource "google_compute_firewall" "absent" {
  for_each      = local.absent_fw
  name          = each.key
  network       = each.value.network
  priority      = each.value.priority
  source_ranges = [each.value.source]
  description   = each.value.description

  allow {
    protocol = each.value.protocol
    ports    = each.value.ports
  }
}

# Least-privilege grants (#2063, terraform.json .iam_grants). Created before any absent IAM member is
# destroyed, so removing roles/owner never leaves the CI identity without the roles it uses.
locals {
  iam_grants = {
    for g in flatten([for x in try(local.config.iam_grants, []) : [for r in x.roles : { role = r, member = x.member }]]) :
    "${g.role} ${g.member}" => g
  }
}

resource "google_project_iam_member" "grants" {
  for_each = local.iam_grants
  project  = local.config.provider.project_id
  role     = each.value.role
  member   = each.value.member
}

resource "google_project_iam_member" "absent" {
  for_each   = local.absent_iam
  project    = local.config.provider.project_id
  role       = each.value.role
  member     = each.value.member
  depends_on = [google_project_iam_member.grants]
}

# =============================================================================
# Audit logs (#2063: Data Access logs so every Vertex AI caller is recorded)
# =============================================================================

resource "google_project_iam_audit_config" "svc" {
  for_each = { for a in try(local.config.audit_logs, []) : a.service => a }
  project  = local.config.provider.project_id
  service  = each.key
  dynamic "audit_log_config" {
    for_each = each.value.log_types
    content {
      log_type = audit_log_config.value
    }
  }
}

# =============================================================================
# Outputs
# =============================================================================

output "static_ips" {
  value       = { for name, ip in google_compute_address.ips : name => ip.address }
  description = "Static public IPs"
}

output "instances" {
  value       = { for name, vm in google_compute_instance.vms : name => vm.network_interface[0].access_config[0].nat_ip }
  description = "Instance IPs"
}

output "cloud_run_urls" {
  value       = { for name, svc in google_cloud_run_v2_service.svc : name => svc.uri }
  description = "Cloud Run service URLs (managed entries only)"
}

output "cloud_run_skipped_missing_secrets" {
  description = "Managed services held back because a secret_env secret has no synced value yet."
  value       = local.cloud_run_skipped
}

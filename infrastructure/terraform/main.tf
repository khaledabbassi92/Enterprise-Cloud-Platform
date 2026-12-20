module "platform_artifacts" {
  source        = "./modules/artifact-bucket"
  bucket_name   = "${var.project_name}-artifacts"
  force_destroy = var.force_destroy_bucket
}

module "platform_metadata" {
  source     = "./modules/metadata-table"
  table_name = "${var.project_name}-metadata"
}

module "platform_events" {
  source     = "./modules/event-queue"
  queue_name = "${var.project_name}-events"
}

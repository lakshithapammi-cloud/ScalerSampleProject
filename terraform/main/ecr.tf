# Private ECR repository for the application images (v1, v2, ...).
resource "aws_ecr_repository" "app" {
  name                 = "devops-task-board"
  image_tag_mutability = "MUTABLE"

  # Assessment convenience: lets `terraform destroy` remove images and
  # then the repository. In production, prefer IMMUTABLE tags and keep
  # the repository.
  force_delete = true

  image_scanning_configuration {
    scan_on_push = true
  }
}
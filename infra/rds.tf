resource "aws_db_subnet_group" "main" {
  name       = "${local.name_prefix}-rds-subnets"
  subnet_ids = aws_subnet.private_db[*].id

  tags = {
    Name = "${local.name_prefix}-rds-subnet-group"
  }
}

resource "aws_kms_key" "rds" {
  description             = "KMS key for ${local.name_prefix} RDS PostgreSQL encryption at rest"
  deletion_window_in_days = 7
  enable_key_rotation     = true

  tags = {
    Name = "${local.name_prefix}-rds-kms"
  }
}

resource "aws_db_instance" "primary" {
  identifier     = "${local.name_prefix}-postgres"
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  db_name  = var.db_name
  username = var.db_username
  password = random_password.rds_password.result

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.rds.arn

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  multi_az               = var.environment == "prod"

  backup_retention_period         = var.db_backup_retention_period
  backup_window                   = "03:00-04:00"
  maintenance_window              = "sun:04:30-sun:05:30"
  auto_minor_version_upgrade      = true
  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  deletion_protection       = var.environment == "prod"
  skip_final_snapshot       = var.environment != "prod"
  final_snapshot_identifier = var.environment == "prod" ? "${local.name_prefix}-final-snapshot" : null

  tags = {
    Name = "${local.name_prefix}-postgres"
  }
}

# Optional RDS Read Replica for read-heavy scaling in staging/prod
resource "aws_db_instance" "read_replica" {
  count               = var.enable_read_replica ? 1 : 0
  identifier          = "${local.name_prefix}-postgres-replica"
  replicate_source_db = aws_db_instance.primary.identifier
  instance_class      = var.db_instance_class

  storage_encrypted      = true
  kms_key_id             = aws_kms_key.rds.arn
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false
  max_allocated_storage  = var.db_max_allocated_storage
  skip_final_snapshot    = true

  tags = {
    Name = "${local.name_prefix}-postgres-replica"
  }
}

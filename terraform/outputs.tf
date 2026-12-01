output "vpc_id" {
  value = aws_vpc.main.id
}

output "s3_bucket" {
  value = aws_s3_bucket.bank_docs.bucket
}

output "rds_endpoint" {
  value = aws_db_instance.bank.endpoint
}

output "eks_cluster_name" {
  value = aws_eks_cluster.main.name
}

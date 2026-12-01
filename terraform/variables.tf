variable "aws_region" {
  type    = string
  default = "eu-west-1"
}

variable "project" {
  type    = string
  default = "secure-compliance-bank"
}

variable "db_username" {
  type    = string
  default = "bankadmin"
}


variable "db_name" {
  type    = string
  default = "bankdb"
}

variable "cluster_name" {
  type    = string
  default = "secure-bank-eks"
}

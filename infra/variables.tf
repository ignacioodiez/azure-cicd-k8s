variable "location" {
  type    = string
  default = "polandcentral"
}

variable "resource_group_name" {
  type    = string
  default = "rg-cicd-demo"
}

variable "acr_name" {
  type        = string
  description = "Nombre del ACR: unico en todo Azure, solo minusculas y numeros"
  default     = "acrnachocicd40918"
}
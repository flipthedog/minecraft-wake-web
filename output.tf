output "minecraft_eips" {
    value       = { for k, m in module.minecraft_server : k => m.eip }
    description = "Elastic IP addresses keyed by server"
}

output "instance_ids" {
    value       = { for k, m in module.minecraft_server : k => m.instance_id }
    description = "Instance IDs keyed by server"
}

# Output the API URL
output "api_base_url" {
    value       = "https://${aws_api_gateway_rest_api.minecraft_api.id}.execute-api.${data.aws_region.current.id}.amazonaws.com/${aws_api_gateway_stage.prod.stage_name}/start"
    description = "API Gateway base endpoint URL; append /{server}"
}
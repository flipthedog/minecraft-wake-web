output "instance_id" {
  value = module.ec2.id
}

output "public_ip" {
  value = module.ec2.public_ip
}

output "security_group_id" {
  value = module.ec2_security_group.security_group_id
}

output "eip" {
  value = aws_eip.mc_eip.public_ip
}

output "ssm_instance_param" {
  value = aws_ssm_parameter.instance_id.name
}

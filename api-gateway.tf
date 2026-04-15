data "aws_region" "current" {}

# API Gateway REST API
resource "aws_api_gateway_rest_api" "minecraft_api" {
  name        = "minecraft-server-api"
  description = "API to control Minecraft server"
}

# API Gateway resource (/start)
resource "aws_api_gateway_resource" "start" {
  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id
  parent_id   = aws_api_gateway_rest_api.minecraft_api.root_resource_id
  path_part   = "start"
}

# API Gateway resource (/start/{server})
resource "aws_api_gateway_resource" "server" {
  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id
  parent_id   = aws_api_gateway_resource.start.id
  path_part   = "{server}"
}

# API Gateway POST method
resource "aws_api_gateway_method" "start_post" {
  rest_api_id      = aws_api_gateway_rest_api.minecraft_api.id
  resource_id      = aws_api_gateway_resource.server.id
  http_method      = "POST"
  authorization    = "NONE"
  request_parameters = {
    "method.request.path.server" = true
  }
}

# Enable CORS for OPTIONS method
resource "aws_api_gateway_method" "start_options" {
  rest_api_id   = aws_api_gateway_rest_api.minecraft_api.id
  resource_id   = aws_api_gateway_resource.server.id
  http_method   = "OPTIONS"
  authorization = "NONE"
}

resource "aws_api_gateway_integration" "start_options" {
  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id
  resource_id = aws_api_gateway_resource.server.id
  http_method = aws_api_gateway_method.start_options.http_method
  type        = "MOCK"

  request_templates = {
    "application/json" = "{\"statusCode\": 200}"
  }
}

resource "aws_api_gateway_method_response" "start_options" {
  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id
  resource_id = aws_api_gateway_resource.server.id
  http_method = aws_api_gateway_method.start_options.http_method
  status_code = "200"

  response_parameters = {
    "method.response.header.Access-Control-Allow-Headers" = true
    "method.response.header.Access-Control-Allow-Methods" = true
    "method.response.header.Access-Control-Allow-Origin"  = true
  }

  response_models = {
    "application/json" = "Empty"
  }
}

resource "aws_api_gateway_integration_response" "start_options" {
  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id
  resource_id = aws_api_gateway_resource.server.id
  http_method = aws_api_gateway_method.start_options.http_method
  status_code = aws_api_gateway_method_response.start_options.status_code

  response_parameters = {
    "method.response.header.Access-Control-Allow-Headers" = "'Content-Type,X-Api-Key,Authorization'"
    "method.response.header.Access-Control-Allow-Methods" = "'POST,OPTIONS'"
    "method.response.header.Access-Control-Allow-Origin"  = "'*'"
  }
}

resource "aws_api_gateway_gateway_response" "default_4xx" {
  rest_api_id   = aws_api_gateway_rest_api.minecraft_api.id
  response_type = "DEFAULT_4XX"

  response_parameters = {
    "gatewayresponse.header.Access-Control-Allow-Origin"  = "'*'"
    "gatewayresponse.header.Access-Control-Allow-Headers" = "'Content-Type,X-Api-Key,Authorization'"
    "gatewayresponse.header.Access-Control-Allow-Methods" = "'POST,OPTIONS'"
  }
}

resource "aws_api_gateway_gateway_response" "default_5xx" {
  rest_api_id   = aws_api_gateway_rest_api.minecraft_api.id
  response_type = "DEFAULT_5XX"

  response_parameters = {
    "gatewayresponse.header.Access-Control-Allow-Origin"  = "'*'"
    "gatewayresponse.header.Access-Control-Allow-Headers" = "'Content-Type,X-Api-Key,Authorization'"
    "gatewayresponse.header.Access-Control-Allow-Methods" = "'POST,OPTIONS'"
  }
}

# Lambda integration for POST
resource "aws_api_gateway_integration" "lambda_integration" {
  rest_api_id             = aws_api_gateway_rest_api.minecraft_api.id
  resource_id             = aws_api_gateway_resource.server.id
  http_method             = aws_api_gateway_method.start_post.http_method
  integration_http_method = "POST"
  type                    = "AWS_PROXY"
  uri                     = aws_lambda_function.start_minecraft.invoke_arn
}

resource "aws_api_gateway_method_response" "start_post_200" {
  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id
  resource_id = aws_api_gateway_resource.server.id
  http_method = aws_api_gateway_method.start_post.http_method
  status_code = "200"

  response_parameters = {
    "method.response.header.Access-Control-Allow-Origin" = true
  }
}

# Lambda permission for API Gateway
resource "aws_lambda_permission" "api_gateway" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.start_minecraft.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_api_gateway_rest_api.minecraft_api.execution_arn}/*/*"
}

# Deploy API
resource "aws_api_gateway_deployment" "minecraft_deployment" {
  depends_on = [
    aws_api_gateway_integration.lambda_integration,
    aws_api_gateway_integration.start_options,
    aws_api_gateway_gateway_response.default_4xx,
    aws_api_gateway_gateway_response.default_5xx
  ]

  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id

  triggers = {
    redeployment = sha1(jsonencode([
      aws_api_gateway_resource.start.id,
      aws_api_gateway_resource.server.id,
      aws_api_gateway_method.start_post.id,
      aws_api_gateway_method.start_options.id,
      aws_api_gateway_integration.lambda_integration.id,
      aws_api_gateway_integration.start_options.id,
      aws_api_gateway_integration_response.start_options.id,
      aws_api_gateway_gateway_response.default_4xx.id,
      aws_api_gateway_gateway_response.default_5xx.id
    ]))
  }

  lifecycle {
    create_before_destroy = true
  }
}

# API Gateway Stage
resource "aws_api_gateway_stage" "prod" {
  deployment_id = aws_api_gateway_deployment.minecraft_deployment.id
  rest_api_id   = aws_api_gateway_rest_api.minecraft_api.id
  stage_name    = "prod"
}

# Method settings for throttling at stage level
resource "aws_api_gateway_method_settings" "prod_settings" {
  rest_api_id = aws_api_gateway_rest_api.minecraft_api.id
  stage_name  = aws_api_gateway_stage.prod.stage_name
  method_path = "*/*"

  settings {
    throttling_rate_limit  = var.api_throttle_rate_limit
    throttling_burst_limit = var.api_throttle_burst_limit
  }
}


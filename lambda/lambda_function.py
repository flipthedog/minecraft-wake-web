import boto3
import os
import json
import base64
import re
import urllib.error
import urllib.parse
import urllib.request

ssm = boto3.client('ssm')
ec2 = boto3.client('ec2')
PARAM_PREFIX = os.environ.get('PARAM_PREFIX', '/minecraft')
TURNSTILE_SECRET_KEY = os.environ.get('TURNSTILE_SECRET_KEY', '')
TURNSTILE_EXPECTED_HOSTNAMES = {
    hostname.strip().lower()
    for hostname in os.environ.get('TURNSTILE_EXPECTED_HOSTNAMES', '').split(',')
    if hostname.strip()
}
SERVER_NAME_PATTERN = re.compile(r'^[A-Za-z0-9_-]{1,64}$')


def response(status_code, body):
    return {
        'statusCode': status_code,
        'headers': {
            'Access-Control-Allow-Origin': '*',
            'Access-Control-Allow-Headers': 'Content-Type,X-Api-Key,Authorization',
            'Access-Control-Allow-Methods': 'POST,OPTIONS',
            'Content-Type': 'text/plain'
        },
        'body': body
    }

def get_parameter(name):
    response = ssm.get_parameter(Name=name, WithDecryption=True)
    return response['Parameter']['Value']


def parse_json_body(event):
    body = event.get('body')
    if not body:
        return {}

    if event.get('isBase64Encoded'):
        body = base64.b64decode(body).decode('utf-8')

    try:
        return json.loads(body)
    except json.JSONDecodeError:
        return {}


def get_client_ip(event):
    request_context = event.get('requestContext') or {}
    identity = request_context.get('identity') or {}
    return identity.get('sourceIp', '')


def verify_turnstile(token, remote_ip):
    if not TURNSTILE_SECRET_KEY:
        print('Turnstile secret key is not configured')
        return False

    payload = urllib.parse.urlencode({
        'secret': TURNSTILE_SECRET_KEY,
        'response': token,
        'remoteip': remote_ip,
    }).encode('utf-8')

    request = urllib.request.Request(
        'https://challenges.cloudflare.com/turnstile/v0/siteverify',
        data=payload,
        headers={'Content-Type': 'application/x-www-form-urlencoded'},
        method='POST',
    )

    try:
        with urllib.request.urlopen(request, timeout=5) as response_handle:
            verification = json.loads(response_handle.read().decode('utf-8'))
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
        print(f'Turnstile verification failed: {exc}')
        return False

    if not verification.get('success'):
        print(f"Turnstile rejected request: {verification.get('error-codes', [])}")
        return False

    hostname = str(verification.get('hostname', '')).lower()
    if TURNSTILE_EXPECTED_HOSTNAMES and hostname not in TURNSTILE_EXPECTED_HOSTNAMES:
        print(f'Turnstile hostname mismatch: {hostname}')
        return False

    return True

def lambda_handler(event, context):
    try:
        server = None
        if event.get('pathParameters') and event['pathParameters'].get('server'):
            server = event['pathParameters']['server']
        elif event.get('queryStringParameters') and event['queryStringParameters']:
            server = event['queryStringParameters'].get('server')

        if not server:
            return response(400, 'Missing server name')

        if not SERVER_NAME_PATTERN.match(server):
            return response(400, 'Invalid server name')

        body = parse_json_body(event)
        turnstile_token = body.get('turnstileToken')
        if not turnstile_token:
            return response(400, 'Missing Turnstile token')

        if not verify_turnstile(turnstile_token, get_client_ip(event)):
            return response(403, 'Challenge verification failed')

        param_name = f"{PARAM_PREFIX}/{server}/instance_id"
        instance_id = get_parameter(param_name)

        ec2_response = ec2.describe_instances(InstanceIds=[instance_id])
        instance = ec2_response['Reservations'][0]['Instances'][0]
        state = instance['State']['Name']

        if state == 'stopped':
            ec2.start_instances(InstanceIds=[instance_id])
            message = f'Starting {server}. Please give it a minute before connecting.'
        elif state == 'running':
            message = f'{server} is already running.'
        else:
            message = f'{server} is currently {state} and cannot be started right now.'

        return response(200, message)

    except Exception as e:
        print(f'Error: {str(e)}')
        return response(500, 'Unable to start the server right now')

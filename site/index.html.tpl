<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Minecraft Server Control</title>
    <script src="https://challenges.cloudflare.com/turnstile/v0/api.js" async defer></script>
</head>
<body>
    <h1>Minecraft Server Control: ${server_name}</h1>
    <div class="cf-turnstile" data-sitekey="${turnstile_site_key}" data-callback="onTurnstileSuccess" data-expired-callback="onTurnstileExpired"></div>
    <button id="startButton" type="button" style="padding: 14px 20px; font-size: 18px; cursor: pointer;" disabled>
        🚀 Start ${server_name}
    </button>
    <p id="status" style="margin: 6px 0 0 0;"></p>

<script>
    const API_URL = "${api_url}";

    const btn = document.getElementById('startButton');
    const status = document.getElementById('status');
    let turnstileToken = '';

    window.onTurnstileSuccess = (token) => {
        turnstileToken = token;
        btn.disabled = false;
        status.innerText = '';
    };

    window.onTurnstileExpired = () => {
        turnstileToken = '';
        btn.disabled = true;
        status.innerText = 'Please complete the challenge again.';
    };

    btn.onclick = async (event) => {
        event.preventDefault();

        if (!turnstileToken) {
            status.innerText = 'Complete the challenge first.';
            return;
        }

        btn.disabled = true;
        status.innerText = 'Sending wake-up signal...';

        try {
            const response = await fetch(API_URL, {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({ turnstileToken })
            });
            const text = await response.text();
            status.innerText = text;
        } catch (err) {
            status.innerText = `Error: $${err}`;
        } finally {
            turnstileToken = '';
            btn.disabled = true;
            if (window.turnstile) {
                window.turnstile.reset();
            }
        }
    };
</script>
</body>
</html>
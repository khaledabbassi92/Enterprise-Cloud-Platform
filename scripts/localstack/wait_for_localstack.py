import sys
import time
from urllib.error import URLError
from urllib.request import urlopen

url = "http://localhost:4566/_localstack/health"
for attempt in range(60):
    try:
        with urlopen(url, timeout=3) as response:
            if response.status == 200:
                print("LocalStack is healthy.")
                sys.exit(0)
    except (URLError, TimeoutError):
        pass
    time.sleep(2)
print(f"LocalStack did not become healthy: {url}", file=sys.stderr)
sys.exit(1)

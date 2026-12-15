"""VoiceShift LAN diagnostic. Only echo exact, silent VSL1 frames."""
import argparse
import ipaddress
import socket
import time

NETWORKS = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "127.0.0.0/8")))
PORT = 49321

def local(value):
    address = ipaddress.IPv4Address(value)
    if not any(address in n for n in NETWORKS):
        raise ValueError("Use loopback or a private IPv4 address")
    return str(address)

def frame(i):
    if not 1 <= i <= 20:
        raise ValueError("Expected sequence 1..20")
    return b"VSL1" + bytes([i]) + bytes(960)

def respond(sock, expected):
    message, source = sock.recvfrom(966)
    if source[0] != expected or len(message) != 965:
        return False
    if 1 <= message[4] <= 20 and message == frame(message[4]):
        sock.sendto(message, source)
        return True
    return False

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bind", type=local, default="127.0.0.1")
    parser.add_argument("--phone", type=local, default="127.0.0.1")
    args = parser.parse_args()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((args.bind, PORT))
        print(f"VSL1 UDP {args.bind}:{PORT} | peer {args.phone} | 120 seconds", flush=True)
        sock.settimeout(1)
        deadline = time.monotonic() + 120
        count = 0
        while time.monotonic() < deadline and count < 200:
            try:
                if respond(sock, args.phone):
                    count += 1
                    time.sleep(0.002)
            except TimeoutError:
                continue
        print(f"Returned {count} test frames")

if __name__ == "__main__":
    main()

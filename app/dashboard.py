import socket

from flask import Flask, jsonify, render_template

app = Flask(__name__)


@app.get("/")
def index():
    return render_template("index.html")


@app.get("/api/status")
def status():
    try:
        with socket.create_connection(("127.0.0.1", 1236), timeout=1) as connection:
            connection.sendall(b"automation.fallback_active\nquit\n")
            with connection.makefile("r", encoding="ascii") as response:
                value = response.readline().strip()
    except OSError:
        return jsonify(source="unavailable"), 503

    sources = {"true": "backup", "false": "program"}
    if value not in sources:
        return jsonify(source="unavailable"), 503
    return jsonify(source=sources[value])

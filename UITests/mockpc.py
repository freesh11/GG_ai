import json, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
MODEL="gemma-4-26b-a4b-heretic-styletune-v2-head.i1-Q5_K_M.gguf"
S=dict(current=MODEL,title="Gemma 4 26B-A4B StyleTune V2 · uncensored",ready=True,status="Running",error="",downloading=None,
  downloaded=[MODEL,"Lyra-v4-12B-abliterated.Q4_K_M.gguf","my-own-model-with-a-really-long-file-name-v3.Q4_K_M.gguf"],context=16384,compact=True,gpu=True,version=13,latest=14,updating=False)
REPLY='*she flicks your forehead* "oh now you show up? i was this close to eating your half of the pizza"\n\n*she scoots over on the couch* "sit. you\'re picking the movie, and if it\'s boring i\'m never letting it go"'
class H(BaseHTTPRequestHandler):
    def out(s,o,c=200):
        b=json.dumps(o).encode(); s.send_response(c); s.send_header("Content-Type","application/json"); s.send_header("Content-Length",str(len(b))); s.end_headers(); s.wfile.write(b)
    def do_GET(s):
        p=s.path.split("?")[0]
        if p=="/props": return s.out(dict(model_path="C:\\m\\"+MODEL,chat_template="<|turn>"))
        if p=="/state": return s.out(S)
        if p=="/hello": return s.out(dict(app="SystemHelper",port=8765,model=S["title"]))
        s.out({"error":"no"},404)
    def do_POST(s):
        body=json.loads(s.rfile.read(int(s.headers.get("Content-Length",0))) or b"{}"); p=s.path.split("?")[0]
        if p=="/tokenize": return s.out(dict(tokens=[0]*(len(body["content"])//4)))
        if p=="/use":
            if "my-own" in body["file"]: return s.out(dict(error="That model can't be used."),400)
            if body["file"] not in S["downloaded"]: S["downloading"]=dict(file=body["file"],done=600000000,total=21700000000)
            return s.out({})
        if p=="/cancel": S["downloading"]=None; return s.out({})
        if p=="/embed": return s.out(dict(data=[dict(index=i,embedding=[0.1]*8) for i in range(len(body["input"]))]))
        if p=="/memory-chat": return s.out(dict(choices=[dict(message=dict(content='{"scene":"On the couch.","mood":"playful","relationship":"Status: friends","others":"none"}'))]))
        if p=="/completion":
            if not body.get("stream"): return s.out(dict(content=""))
            s.send_response(200); s.send_header("Content-Type","text/event-stream"); s.end_headers()
            try:
                time.sleep(1.5)
                for w in REPLY.split(" "):
                    s.wfile.write(("data: "+json.dumps(dict(content=w+" ",stop=False))+"\n\n").encode()); s.wfile.flush(); time.sleep(0.12)
                s.wfile.write(("data: "+json.dumps(dict(content="",stop=True,stop_type="eos",tokens_predicted=50,tokens_cached=900,timings=dict(predicted_per_second=34.2,prompt_n=60,prompt_ms=400)))+"\n\n").encode())
            except (BrokenPipeError,ConnectionResetError): print("client left mid-reply",flush=True)
            return
        s.out({})
for port in (8766,): threading.Thread(target=ThreadingHTTPServer(("0.0.0.0",port),H).serve_forever,daemon=True).start()
ThreadingHTTPServer(("0.0.0.0",8765),H).serve_forever()

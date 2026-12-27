## A turn that stops while the editor agent adapter is creating its session
## sends nothing when the session arrives.
##
## The adapter mints a session on a chat's first prompt and submits that
## turn's prompt from the creation's answer. The answer is asynchronous, so
## the turn that asked for it can stop first: it is ended
## (`endAgentTurn`), or the owner that holds the chat is disposed. The
## answer still belongs to that turn: it must neither mark the chat
## streaming nor send the stopped turn's prompt. The session it brings is
## kept, so the next turn uses it instead of creating another.
##
## Real Node fetch/HTTP boundary, as in `test_browser_agent_lifecycle`: the
## `BrowserAgentClient`, the production adapter and the chat ViewModels are
## the real ones. Only the daemon peer is controlled, so it can hold the
## session creation's response until the turn has stopped, and it records
## the text of every prompt it receives.
import isonim/core/[owner, signals]
import isonim/editor/[types, viewmodels]
import isonim/editor/design_review/[browser_agent_client, editor_agent_adapter]

var editor: EditorVM
var client: BrowserAgentClient

proc setup(url: cstring) =
  installAgentDispatcher()
  editor = createEditorVM()
  client = newBrowserAgentClient($url)
  editor.chat.configureAgentAdaptersWithClient(client, absAcp)

proc prompt(text: cstring) =
  editor.chat.inputText.val = $text
  doAssert editor.sendAgentPrompt()
  doAssert editor.chat.promptInFlight
  doAssert editor.chat.connectionState.val == "connecting"

var endedState: string
proc endTurn() =
  ## The turn stops while its session is still being created.
  editor.chat.endAgentTurn()
  doAssert not editor.chat.promptInFlight
  endedState = editor.chat.connectionState.val

proc sessionArrived(): bool = client.activeSessionId == "backend"

proc verifyEnded() =
  ## The creation's answer reached the adapter: the session is kept, and the
  ## ended turn changed nothing else.
  doAssert client.activeSessionId == "backend"
  doAssert not editor.chat.promptInFlight
  doAssert editor.chat.connectionState.val == endedState,
    "an ended turn's session marked the chat " &
      editor.chat.connectionState.val

proc promptAgain(text: cstring) =
  ## Asked through the adapter: `endAgentTurn` only stops the turn, and
  ## leaves the chat's session status to its caller (a close), so the
  ## editor's send would still read the chat as loading.
  doAssert editor.chat.promptAdapter($text, AgentPromptContext())
  doAssert editor.chat.connectionState.val == "streaming"

proc replyShown(): bool =
  editor.chat.messages.val.len > 0 and
    editor.chat.messages.val[^1].text == "reply to second"

# The disposed case: the chat belongs to an owner that is disposed while the
# session is created, as a fixture or a host that drops the chat would do.
var disposedChat: AgentChatVM
var disposedClient: BrowserAgentClient
var disposeChat: proc() {.closure.}

proc promptDisposable(url: cstring) =
  createRoot do (dispose: proc()):
    disposedChat = createAgentChatVM()
    disposedClient = newBrowserAgentClient($url)
    disposedChat.configureAgentAdaptersWithClient(disposedClient, absAcp)
    disposeChat = dispose
  doAssert disposedChat.promptAdapter("from a disposed chat",
    AgentPromptContext())
  doAssert disposedChat.connectionState.val == "connecting"

proc disposeOwner() = disposeChat()

proc disposedSessionArrived(): bool =
  disposedClient.activeSessionId == "backend"

proc verifyDisposed() =
  doAssert disposedClient.activeSessionId == "backend"
  doAssert disposedChat.connectionState.val == "connecting",
    "a disposed turn's session marked the chat " &
      disposedChat.connectionState.val

when defined(js):
  {.emit: ["""
  global.window = global;
  const http = require('node:http');
  let createResponse = null, creates = 0;
  const prompts = [];
  const server = http.createServer((req, res) => {
    let body = ''; req.on('data', b => body += b); req.on('end', () => {
      if (req.url === '/api/agent/sessions') { creates++; createResponse = res; }
      else if (req.url === '/api/agent/prompts') {
        const parsed = JSON.parse(body);
        if (parsed.sessionId !== 'backend') throw Error('wrong prompt session');
        const text = parsed.messages[0].content[0].text;
        prompts.push(text);
        res.writeHead(200, {'Content-Type':'text/event-stream'});
        res.write('event: session/update\ndata: '+JSON.stringify({sessionId:'backend',
          update:{sessionUpdate:'agent_message_chunk',content:{type:'text',text:'reply to '+text}}})+'\n\n');
        res.end('event: end\ndata: {"stopReason":"end_turn"}\n\n');
      }
      else { res.statusCode = 404; res.end(); }
    });
  });
  const wait = async p => {
    const deadline = Date.now() + 5000;
    while (!p()) { if(Date.now() > deadline) throw Error('barrier timeout');
      await new Promise(r => setTimeout(r, 2)); }
  };
  const settle = () => new Promise(r => setTimeout(r, 200));
  const answerCreate = () => {
    createResponse.end(JSON.stringify({sessionId:'backend',
      sessionCapabilities:{cancelTurn:false,closeSession:true}}));
    createResponse = null;
  };
  server.listen(0, '127.0.0.1', async () => {
    try {
      const url = 'http://127.0.0.1:' + server.address().port;
      // Ended: the turn ends while its session is created.
      """, setup, """(url);
      """, prompt, """('first'); await wait(() => createResponse);
      """, endTurn, """();
      answerCreate(); await wait(""", sessionArrived, """);
      await settle();
      if (prompts.length !== 0)
        throw Error('an ended turn sent its prompt: ' + JSON.stringify(prompts));
      """, verifyEnded, """();
      // The next turn reuses the session; its prompt is the only one the
      // peer receives, so the ended turn's prompt was never sent.
      """, promptAgain, """('second'); await wait(""", replyShown, """);
      await settle();
      if (creates !== 1) throw Error('the next turn created another session: ' + creates);
      if (JSON.stringify(prompts) !== '["second"]')
        throw Error('prompts sent: ' + JSON.stringify(prompts));
      // Disposed: the chat's owner is disposed while its session is created.
      prompts.length = 0;
      """, promptDisposable, """(url); await wait(() => createResponse);
      """, disposeOwner, """();
      answerCreate(); await wait(""", disposedSessionArrived, """);
      await settle();
      """, verifyDisposed, """();
      if (prompts.length !== 0)
        throw Error('a disposed turn sent its prompt: ' + JSON.stringify(prompts));
      console.log('PASS a turn stopped while its session is created sends nothing');
    } catch(e) { console.error(e); process.exitCode = 1; }
    finally { server.close(); server.closeAllConnections(); }
  });
  """].}
else:
  {.error: "This integration test requires the JavaScript backend".}

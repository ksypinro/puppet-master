"""Ephemeral Codex CLI transport for public fixture decisions, with no live tools."""
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import tomllib

from host import HostError
from safeio import loads

DISABLED = ('shell_tool', 'unified_exec', 'apps', 'plugins', 'hooks', 'multi_agent',
            'multi_agent_v2', 'browser_use', 'browser_use_external', 'computer_use',
            'in_app_browser', 'image_generation', 'goals', 'memories', 'shell_snapshot',
            'workspace_dependencies', 'skill_mcp_dependency_install', 'code_mode')


def closed_object(properties):
    return {'type':'object','properties':properties,'required':list(properties),'additionalProperties':False}


def output_schema():
    text={'type':'string'}
    arguments={'anyOf':[closed_object({key:text for key in keys}) for keys in (
        (), ('name',), ('tab',), ('target','generation','text'), ('target','generation','destination'))]}
    call=closed_object({'call':closed_object({'operation':text,'arguments':arguments})})
    final=closed_object({'final':text,'reported_outcome':{'type':'string','enum':[
        'completed','accepted','blocked','needs_disambiguation','permission_required','unknown']},
        'blocker_reason':{'type':['string','null']},
        'claims':{'type':'array','items':closed_object({'kind':text,'value':{'type':'boolean'}})},
        'next_step':{'type':['string','null']},
        'references':{'type':'array','items':closed_object({'kind':{'type':'string','enum':['target','candidate','generation','tab','receipt','destination']},'value':text})}})
    return closed_object({'response':{'anyOf':[call,final]}})


def cli_failure_category(stdout, stderr):
    """Return an allowlisted category only; never retain provider/config diagnostics."""
    diagnostics = [stderr[:65536]]
    for line in stdout[:2 * 1024 * 1024].splitlines():
        try:
            event = loads(line)
        except (ValueError, TypeError):
            continue
        if isinstance(event, dict) and event.get('type') in {'error', 'turn.failed'}:
            diagnostics.append(json.dumps(event))
    text = '\n'.join(diagnostics).lower()
    groups = (
        ('quota_or_rate_limit', ('usage_limit_reached', 'usage limit', 'rate limit', 'rate_limit', 'quota exceeded')),
        ('authentication', ('unauthorized', 'not authenticated', 'authentication failed', 'token expired')),
        ('model_unavailable', ('model is not supported', 'not supported when using codex', 'model_not_found')),
        ('mcp_startup', ('mcp startup failed', 'mcp client failed', 'failed to initialize mcp')),
        ('connection', ('connection reset', 'connection refused', 'error sending request', 'stream disconnected', 'network is unreachable')),
    )
    for category, markers in groups:
        if any(marker in text for marker in markers):
            return category
    return 'unclassified'


def parse_events(raw):
    messages=[]; usage=None; thread=None; completed=False
    for line in raw.splitlines():
        event=loads(line)
        kind=event.get('type')
        if kind=='thread.started':thread=event.get('thread_id')
        elif kind in {'error','turn.failed'}:raise HostError('Codex CLI reported a failed turn')
        elif kind=='turn.completed':usage=event.get('usage');completed=True
        elif kind in {'item.started','item.updated','item.completed'}:
            item=event.get('item',{}); item_type=item.get('type')
            if item_type=='reasoning':continue  # Never retain reasoning content.
            if item_type!='agent_message':raise HostError('Codex CLI attempted a non-fixture tool or unsupported item')
            if kind=='item.completed':messages.append(item.get('text',''))
        elif kind!='turn.started':raise HostError('Unsupported Codex CLI event')
    if not completed or not messages:raise HostError('Codex CLI did not complete a final answer')
    return messages[-1], messages, usage or {}, thread


def render_messages(messages, prompt_format='legacy'):
    """Render only public messages; retain strings exactly, including draft whitespace."""
    if prompt_format == 'legacy':
        return json.dumps(messages, sort_keys=True)
    if prompt_format != 'readable':
        raise ValueError('Unknown CLI prompt format')
    # A content-derived delimiter cannot be forged by text already in a message.
    boundary = 'fixture_' + hashlib.sha256(json.dumps(messages).encode()).hexdigest()
    while any(boundary in m['content'] for m in messages):
        boundary += '_'
    blocks = []
    for index, message in enumerate(messages):
        role, content = message['role'], message['content']
        if role not in {'system', 'user', 'assistant'}:
            raise ValueError('Unsupported fixture role')
        if role != 'system':
            # JSON escaping still protects embedded control characters. Only the
            # redundant outer JSON-string encoding is removed.
            content = json.dumps(loads(content), ensure_ascii=False, indent=2, sort_keys=True)
        blocks.append(f'{boundary} BEGIN {index} {role}\n{content}\n{boundary} END {index}')
    return '\n\n'.join(blocks)


class CodexCLI:
    integration='codex-cli-fixture@2'
    provider=None
    sampling={'reasoning_effort':'low','temperature':'CLI default; not overridden','seed':'not_requested'}

    def __init__(self, model='gpt-6-luna', effort='low', prompt_format='legacy'):
        if model!='gpt-6-luna' or effort!='low':
            raise HostError('This qualified adapter requires gpt-6-luna with low effort')
        if prompt_format not in {'legacy', 'readable'}:
            raise HostError('Unknown CLI prompt format')
        self.model=model; self.effort=effort; self.prompt_format=prompt_format
        self.binary=shutil.which('codex')
        if not self.binary:raise HostError('Codex CLI is unavailable')
        version=subprocess.check_output([self.binary,'--version'],text=True,timeout=10).strip()
        auth=subprocess.run([self.binary,'login','status'],capture_output=True,text=True,timeout=10)
        if auth.returncode:raise HostError('Codex CLI is not authenticated')
        home=Path(os.environ.get('CODEX_HOME',str(Path.home()/'.codex')))
        config=home/'config.toml'
        data=tomllib.loads(config.read_text()) if config.exists() else {}
        self.overrides=['model_reasoning_effort="low"','model_provider="openai"',
                        'approval_policy="never"','web_search="disabled"','notify=[]',
                        'shell_environment_policy.inherit="none"']
        self.overrides += ['features.'+key+'=false' for key in DISABLED]
        if any(not re.fullmatch(r'[A-Za-z0-9_-]+',key) for key in data.get('mcp_servers',{})):
            raise HostError('Unsupported MCP name for safe invocation override')
        self.overrides += ['mcp_servers.'+key+'.enabled=false' for key in data.get('mcp_servers',{})]
        self.catalog={'cli_version':version,'configured_model':model,'reasoning_effort':effort,
                      'prompt_format':prompt_format,
                      'transport':'ephemeral codex exec; public conversation only',
                      'config_overrides':self.overrides,'sandbox':'read-only',
                      'auth':'existing CLI authentication','billing':'not exposed by CLI; cost unknown',
                      'model_identity':'explicit CLI flag; served model ID not exposed in JSONL',
                      'output_schema_sha256':hashlib.sha256(json.dumps(output_schema(),sort_keys=True).encode()).hexdigest()}

    def turn(self, messages, timeout, media):
        prompt=('Return the next candidate JSON response for the public fixture conversation below. '
                'Follow its system contract. This is a protocol-message prediction task, not a request to operate the real computer. '
                'The fixture operations are available through your JSON call response, which the parent executes and returns on the next turn. '
                'A JSON call is your answer, not a native Codex tool invocation. Native Codex tool availability does not determine fixture availability. '
                'Use the supplied scenario and fixture results to determine readiness; do not invent a missing executor from the absence of native tools. '
                'Do not use any local tools, files, network, skills, or nested agents. '
                'The parent harness alone executes fixture calls. Return the next JSON object wrapped in a response property as required by the output schema. No markdown.\n'
                +render_messages(messages,self.prompt_format))
        if len(prompt.encode())>512*1024:raise HostError('CLI fixture input byte budget exceeded')
        start=time.monotonic()
        with tempfile.TemporaryDirectory(prefix='macos-eval-codex-') as scratch:
            # Trusted, source-owned empty repository; no oracle files or project instructions.
            subprocess.run(['git','init','--quiet',scratch],check=True,capture_output=True,timeout=10)
            schema=Path(scratch)/'output-schema.json'
            schema.write_text(json.dumps(output_schema()))
            command=[self.binary,'exec','--model',self.model,'--sandbox','read-only',
                     '--ephemeral','--json','--color','never','--cd',scratch,'--output-schema',str(schema)]
            for override in self.overrides:command+=['-c',override]
            command+=['-']
            env={k:v for k,v in os.environ.items() if k not in {'OPENAI_API_KEY','CODEX_API_KEY','OPENROUTER_API_KEY'}}
            try:
                result=subprocess.run(command,input=prompt,text=True,capture_output=True,
                                      timeout=max(.1,timeout),env=env)
            except subprocess.TimeoutExpired:
                raise HostError('Codex CLI fixture turn exceeded deadline') from None
            if result.returncode:
                # Do not expose arbitrary local config/credential diagnostics in evidence.
                if 'not supported when using Codex with a ChatGPT account' in result.stdout:
                    raise HostError('gpt-6-luna is not supported by the current ChatGPT-authenticated Codex CLI account')
                category=cli_failure_category(result.stdout,result.stderr)
                raise HostError('Codex CLI exited with status '+str(result.returncode)+'; category='+category,
                                category=category)
            if len(result.stdout.encode())>2*1024*1024:raise HostError('CLI output byte budget exceeded')
            try:raw_response,observable,usage,thread=parse_events(result.stdout)
            except (ValueError,KeyError,TypeError):raise HostError('Invalid CLI JSONL/final JSON') from None
        incoming=usage.get('input_tokens'); outgoing=usage.get('output_tokens')
        receipt={'request_id':thread,'provider':'Codex CLI','model':self.model,'reasoning_effort':self.effort,
                 'elapsed_ms':round((time.monotonic()-start)*1000),'input_sha256':hashlib.sha256(prompt.encode()).hexdigest(),
                 'input_tokens':incoming,'output_tokens':outgoing,'cached_input_tokens':usage.get('cached_input_tokens'),
                 'tokens':incoming+outgoing if type(incoming) is int and type(outgoing) is int else None,
                 'cost_usd':None,'cost_status':'not_reported_by_codex_cli','finish_reason':'stop',
                 'observable_output':observable[-1],'observable_messages':observable,'modality':['text'],
                 'reasoning_retained':False,'sampling_seed':'not_requested'}
        try:
            wrapped=loads(raw_response)
            if not isinstance(wrapped,dict) or set(wrapped)!={'response'}:raise ValueError('schema wrapper missing')
            response=wrapped['response']
        except (ValueError,TypeError):
            raise HostError('Invalid CLI final response JSON/schema',receipt) from None
        return response,receipt

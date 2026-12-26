const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../scenarios/LabLauncher.hta'), 'utf8');
const script = source.match(/<script type="text\/javascript">([\s\S]*?)<\/script>/)[1];
const elements = {};
const launches = [];
let identity = true;
let configMissing = false;
let missingFile = '';
let cancel = false;
let launchError = false;
let closed = false;
let host32 = false;
let nativeEnvironment = true;
const content = new Map();
const folders = new Set();
let readError = false;
let writeError = false;
let timer = null;
const context = vm.createContext({
  document: {
    getElementById(id) {
      return elements[id] || (elements[id] = { style: {}, value: '', scrollIntoView() {} });
    }
  },
  setInterval(callback) { timer = callback; return 1; },
  clearInterval() { timer = null; },
  confirm() { return !cancel; },
  ActiveXObject: function (name) {
    if (name === 'Scripting.FileSystemObject') {
      return {
        FileExists(file) {
          if (file.includes('\\Sysnative\\')) { return host32; }
          if (file.includes('\\Program Files (x86)\\')) { return false; }
          if (file.endsWith('status.json') || file.endsWith('failure.json')) { return content.has(file); }
          return file !== missingFile && !(configMissing && file.endsWith('LabLauncher.config.json'));
        },
        FolderExists(folder) { return folders.has(folder); },
        CreateFolder(folder) { folders.add(folder); },
        CreateTextFile(file, overwrite, unicode) {
          assert.equal(unicode, true, 'Runner exchange files must use UTF-16');
          if (writeError) { throw new Error('Disk write failed'); }
          return { Write(value) { content.set(file, value); }, Close() {} };
        },
        OpenTextFile(file, mode, create, format) {
          if (!file.endsWith('LabLauncher.config.json')) { assert.equal(format, -1, 'Read UTF-16 runner status'); }
          return {
            ReadAll() {
              if (readError) { throw new Error('Status temporarily locked'); }
              return file.endsWith('LabLauncher.config.json') ? JSON.stringify({ useManagedIdentity: identity }) : content.get(file);
            },
            Close() { closed = true; }
          };
        }
      };
    }
    if (name === 'WScript.Shell') {
      return {
        ExpandEnvironmentStrings(value) {
          return value.replace('%ProgramW6432%', nativeEnvironment ? 'C:\\Program Files' : '%ProgramW6432%')
            .replace('%ProgramFiles%', host32 ? 'C:\\Program Files (x86)' : 'C:\\Program Files')
            .replace('%SystemRoot%', 'C:\\Windows');
        }
      };
    }
    if (name === 'Shell.Application') {
      return {
        ShellExecute(...args) {
          if (launchError) { throw new Error('Elevation cancelled'); }
          launches.push(args);
        }
      };
    }
    throw new Error(`Unexpected COM object: ${name}`);
  }
});
vm.runInContext(script, context);
elements['domain-name'] = { value: 'corp.lab.internal' };
elements['netbios-name'] = { value: 'CORP' };
elements['member-count'] = { value: '2' };
context.initialize();
for (const id of ['ad', 'web', 'arc']) {
  assert.equal(elements[`run-${id}`].disabled, false);
}
context.runScenario('ad');
assert.equal(launches.length, 0);
assert.equal(elements['build-panel'].style.display, 'block');
context.startBuild();
assert.equal(launches[0][0], 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe');
assert.match(launches[0][1], /^-NoProfile -WindowStyle Hidden -File "F:\\VMS\\Scenarios\\Invoke-LabScenario.ps1" -Scenario ad -RunId [a-f0-9-]{36}$/);
assert.equal(launches[0][3], 'runas');
assert.equal(launches[0][4], 0);
assert.doesNotMatch(launches[0][1], /Password|Force|Bypass/);
let directory = context.activeRun.directory;
assert.deepEqual(JSON.parse(content.get(directory + '\\request.json')), { domainName: 'corp.lab.internal', netBiosName: 'CORP', memberCount: 2 });
assert.equal(elements['run-web'].disabled, true);
function updateState(overrides = {}) {
  const state = { status: 'running', percent: 33, activity: 'AD lab', message: 'Joining members', logs: ['Creating DC', 'Joining members'], prompt: null, ...overrides };
  content.set(context.activeRun.directory + '\\status.json', JSON.stringify(state));
  context.pollBuild();
}
context.runScenario('web');
assert.equal(launches.length, 1);
assert.match(elements.status.innerText, /already active/);
updateState();
assert.equal(elements['build-progress'].style.width, '33%');
assert.match(elements['build-log'].innerText, /Creating DC\r\nJoining members/);
updateState({ updatedAt: new Date(Date.now() - 180000).toISOString() });
assert.match(elements.status.innerText, /over two minutes old/);
updateState({ updatedAt: new Date().toISOString() });
assert.match(elements.status.innerText, /Build running/);
updateState({ status: 'waiting', prompt: { id: 'prompt-1', text: 'Type yes to continue' } });
assert.equal(elements['prompt-panel'].style.display, 'block');
elements['prompt-value'].value = 'yes';
context.sendResponse();
assert.deepEqual(JSON.parse(content.get(directory + '\\response.json')), { id: 'prompt-1', value: 'yes' });
assert.equal(elements['send-response'].disabled, true);
updateState({ status: 'completed', percent: 100, message: 'Done' });
assert.equal(context.activeRun, null);
assert.equal(timer, null);
assert.match(elements.status.innerText, /Build completed/);
context.runScenario('web');
context.startBuild();
assert.match(launches[1][1], / -Scenario web -RunId /);
content.set(context.activeRun.directory + '\\failure.json', JSON.stringify({
  status: 'failed', percent: -1, activity: 'web', message: 'SQL install failed', logs: ['Primary status could not be published'], prompt: null
}));
context.pollBuild();
assert.match(elements.status.innerText, /Build failed.*SQL install failed/);
assert.equal(elements['build-progress'].className, 'progress-fill progress-indeterminate');
context.runScenario('arc');
context.startBuild();
assert.equal(launches[2][0], 'C:\\Program Files\\PowerShell\\7\\pwsh.exe');
assert.match(launches[2][1], / -Scenario arc -RunId /);
assert.deepEqual(JSON.parse(content.get(context.activeRun.directory + '\\request.json')), {});
assert.equal(closed, true);
assert.equal(context.arcArguments(new context.ActiveXObject('Scripting.FileSystemObject')), ' -EnableMonitoring -UseManagedIdentity');
updateState({ status: 'cancelled', message: 'Credential dialog cancelled' });
assert.match(elements.status.innerText, /Build cancelled/);
identity = false;
assert.equal(context.arcArguments(new context.ActiveXObject('Scripting.FileSystemObject')), ' -EnableMonitoring');
const successfulLaunches = launches.length;
identity = 'true';
context.runScenario('arc');
assert.match(elements.status.innerText, /boolean/);
configMissing = true;
context.runScenario('arc');
assert.match(elements.status.innerText, /configuration is missing/);
context.runScenario('constructor');
assert.match(elements.status.innerText, /Unknown scenario/);
configMissing = false;
missingFile = 'F:\\VMS\\Scenarios\\Deploy-ADScenario.ps1';
context.initialize();
assert.equal(elements['run-ad'].disabled, true);
context.runScenario('ad');
assert.match(elements.status.innerText, /missing/);
missingFile = '';
cancel = true;
context.runScenario('ad');
context.startBuild();
assert.match(elements.status.innerText, /Cancelled/);
cancel = false;
launchError = true;
context.runScenario('ad');
context.startBuild();
assert.match(elements.status.innerText, /Elevation cancelled/);
assert.equal(launches.length, successfulLaunches);
launchError = false;
identity = true;
host32 = true;
context.initialize();
assert.equal(elements['run-arc'].disabled, false);
context.runScenario('arc');
context.startBuild();
assert.equal(launches.at(-1)[0], 'C:\\Program Files\\PowerShell\\7\\pwsh.exe');
updateState({ status: 'completed', percent: 100 });
context.runScenario('ad');
context.startBuild();
assert.equal(launches.at(-1)[0], 'C:\\Windows\\Sysnative\\WindowsPowerShell\\v1.0\\powershell.exe');
updateState({ status: 'completed', percent: 100 });
host32 = false;
nativeEnvironment = false;
context.runScenario('arc');
context.startBuild();
assert.equal(launches.at(-1)[0], 'C:\\Program Files\\PowerShell\\7\\pwsh.exe');
updateState({ status: 'completed', percent: 100 });
missingFile = 'C:\\Program Files\\PowerShell\\7\\pwsh.exe';
context.initialize();
assert.equal(elements['run-arc'].disabled, true);
assert.match(elements['file-arc'].innerText, /PowerShell missing: C:\\Program Files\\PowerShell\\7\\pwsh.exe/);
missingFile = 'F:\\VMS\\Scenarios\\Deploy-ArcScenario.ps1';
context.initialize();
assert.equal(elements['run-arc'].disabled, true);
assert.match(elements['file-arc'].innerText, /Script missing: F:\\VMS\\Scenarios\\Deploy-ArcScenario.ps1/);
missingFile = 'F:\\VMS\\Scenarios\\Invoke-LabScenario.ps1';
context.initialize();
assert.equal(elements['run-ad'].disabled, true);
assert.match(elements['file-ad'].innerText, /Runner missing/);
missingFile = '';
context.runScenario('ad');
elements['domain-name'].value = 'corp.lab; calc';
const beforeValidation = launches.length;
context.startBuild();
assert.equal(launches.length, beforeValidation);
assert.match(elements.status.innerText, /valid DNS domain/);
elements['domain-name'].value = 'corp.lab.internal';
for (const invalidDomain of ['corp', 'corp..lab', '-corp.lab', 'corp.lab-', `${'a'.repeat(64)}.lab`]) {
  elements['domain-name'].value = invalidDomain;
  context.startBuild();
  assert.equal(launches.length, beforeValidation);
  assert.match(elements.status.innerText, /valid DNS domain/);
}
elements['domain-name'].value = 'corp.lab.internal';
elements['netbios-name'].value = '-CORP';
context.startBuild();
assert.equal(launches.length, beforeValidation);
assert.match(elements.status.innerText, /NetBIOS name/);
elements['netbios-name'].value = 'CORP';
writeError = true;
context.startBuild();
assert.equal(launches.length, beforeValidation);
assert.match(elements.status.innerText, /Disk write failed/);
writeError = false;
context.startBuild();
context.activeRun.started -= 180000;
context.pollBuild();
assert.match(elements.status.innerText, /No runner status received/);
assert.notEqual(context.activeRun, null);
readError = true;
content.set(context.activeRun.directory + '\\status.json', '{}');
context.pollBuild(); context.pollBuild(); context.pollBuild();
assert.match(elements.status.innerText, /cannot read build progress/i);
assert.notEqual(context.activeRun, null);
readError = false;
updateState({ percent: 1.5 });
context.pollBuild(); context.pollBuild();
assert.match(elements.status.innerText, /invalid status record/);
updateState({ status: 'waiting', prompt: { id: 'prompt-2', text: 'Type yes' } });
elements['prompt-value'].value = 'x'.repeat(1025);
context.sendResponse();
assert.match(elements.status.innerText, /too long/);
updateState({ status: 'completed', percent: 100 });
console.log('PASS: hidden fixed runner commands, setup options, progress, prompts, terminal states, and explicit errors');
console.log('PASS: 32-bit HTA resolves native PowerShell and reports exact missing prerequisites');

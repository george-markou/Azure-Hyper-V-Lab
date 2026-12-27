const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../archive/LabLauncher.hta'), 'utf8');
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
let onLaunch = null;
let confirmationMessage = '';
let windowCloses = 0;
let moveError = false;
let writeEvents = [];
function createElement() {
  return {
    style: {}, value: '', children: [], scrollIntoView() {},
    focus() { context.document.activeElement = this; },
    get firstChild() { return this.children[0]; },
    appendChild(child) { this.children.push(child); },
    removeChild(child) { this.children.splice(this.children.indexOf(child), 1); },
    setAttribute(name, value) { this[name] = String(value); }
  };
}
const context = vm.createContext({
  window: { close() { windowCloses++; } },
  document: {
    documentElement: { clientWidth: 1280, clientHeight: 800 },
    body: { style: {} },
    createElement,
    getElementById(id) {
      return elements[id] || (elements[id] = createElement());
    }
  },
  setInterval(callback) { timer = callback; return 1; },
  clearInterval() { timer = null; },
  confirm(message) { confirmationMessage = message; return !cancel; },
  ActiveXObject: function (name) {
    if (name === 'Scripting.FileSystemObject') {
      return {
        FileExists(file) {
          if (file.includes('\\Sysnative\\')) { return host32; }
          if (file.includes('\\Program Files (x86)\\')) { return false; }
          if (file.endsWith('status.json') || file.endsWith('failure.json') || file.endsWith('last-run.json') || file.endsWith('active-run.json') || file.endsWith('cancel.json') || file.endsWith('cancel.json.tmp')) { return content.has(file); }
          return file !== missingFile && !(configMissing && file.endsWith('LabLauncher.config.json'));
        },
        FolderExists(folder) { return folders.has(folder); },
        CreateFolder(folder) { folders.add(folder); },
        DeleteFile(file) { content.delete(file); },
        MoveFile(from, to) {
          writeEvents.push(['move', from, to]);
          if (moveError) { throw new Error('Move failed'); }
          if (content.has(to)) { throw new Error('Destination exists'); }
          assert.ok(content.has(from));
          content.set(to, content.get(from));
          content.delete(from);
        },
        CreateTextFile(file, overwrite, unicode) {
          assert.equal(unicode, true, 'Runner exchange files must use UTF-16');
          if (writeError) { throw new Error('Disk write failed'); }
          return {
            Write(value) { writeEvents.push(['write', file]); content.set(file, value); },
            Close() { writeEvents.push(['close', file]); }
          };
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
          if (onLaunch) { onLaunch(); }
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
elements['client-count'] = { value: '1' };
elements['vm-prefix'] = { value: 'LAB' };
elements['dc-ip'] = { value: '172.16.0.5' };
elements['arc-target-mode'] = { value: 'prefix' };
context.initialize();
for (const [width, height, zoom] of [[1280, 800, 1], [1920, 1080, 1], [2560, 1440, 4 / 3], [2545, 1440, 2545 / 1920], [3840, 2160, 2], [5120, 2880, 2], [768, 600, 1]]) {
  context.document.documentElement.clientWidth = width;
  context.document.documentElement.clientHeight = height;
  context.window.onresize();
  assert.equal(context.document.body.style.zoom, undefined, 'Viewport measurements must not depend on body zoom');
  assert.equal(elements['launcher-shell'].style.zoom, zoom);
  assert.ok(Math.abs(parseFloat(elements['launcher-shell'].style.width) * zoom - width) < 0.001,
    'The scaled table must not use an unadjusted 100% width');
  assert.ok(Math.abs(parseFloat(elements['launcher-shell'].style.height) * zoom - height) < 0.001);
  assert.equal(elements['exit-overlay'].style.zoom, zoom);
  assert.ok(Math.abs(parseFloat(elements['exit-overlay'].style.width) * zoom - width) < 0.001);
  assert.ok(Math.abs(parseFloat(elements['exit-overlay'].style.height) * zoom - height) < 0.001);
}
context.document.documentElement.clientWidth = 1280;
context.document.documentElement.clientHeight = 800;
context.window.onresize();
console.log('PASS: scaled tables and exit dialogs fit the unscaled viewport, allow for scrollbars, and reset on smaller windows');
for (const id of ['bootstrap', 'ad', 'web', 'arc', 'client']) {
  assert.equal(elements[`run-${id}`].disabled, false);
  assert.equal(elements[`file-${id}`].innerText, 'Ready');
}
assert.equal(elements['bootstrap-state'].innerText, 'Files found');
assert.equal(elements['iso-state'].innerText, 'Found');
assert.equal(elements['disk-state'].innerText, 'Found');
for (const missing of ['F:\\VMS\\ISO\\WindowsServer2025Eval.iso', 'F:\\VMS\\Templates\\WS2025-Base.vhdx']) {
  missingFile = missing;
  context.initialize(false);
  assert.equal(elements['bootstrap-state'].innerText, 'Not completed');
  assert.equal(elements[missing.includes('\\ISO\\') ? 'iso-state' : 'disk-state'].innerText, 'Missing');
  assert.equal(elements['tile-status-bootstrap'].innerText, '');
}
missingFile = '';
context.initialize(false);
assert.equal(elements['bootstrap-state'].innerText, 'Files found');
context.document.getElementById('advanced-fields').style.display = 'none';
context.toggleAdvanced();
assert.equal(elements['advanced-fields'].style.display, 'block');
assert.equal(elements['toggle-advanced']['aria-expanded'], 'true');
context.toggleAdvanced();
assert.equal(elements['advanced-fields'].style.display, 'none');
console.log('PASS: Bootstrap checks both files on opening and advanced settings remain accessible');
context.runScenario('ad');
assert.equal(launches.length, 0);
assert.equal(elements['build-panel'].style.display, 'block');
assert.equal(elements['home-choices'].style.display, 'none');
assert.equal(elements['back-home'].style.display, 'inline-block');
assert.equal(elements['page-hero'].className, 'hero hero-detail');
assert.equal(elements['summary-panel'].style.display, '');
assert.equal(context.document.activeElement, elements['back-home']);
context.closeSetup();
assert.equal(elements['home-choices'].style.display, 'block');
assert.equal(context.document.activeElement, elements['step-ad']);
context.runScenario('ad');
assert.equal(elements['run-ad'].className, 'nav active');
assert.equal(elements['step-ad'].className, 'step-button active');
assert.equal(elements['build-details'].style.display, 'none');
assert.equal(elements['toggle-details']['aria-expanded'], 'false');
context.chooseDetailsTab('map');
assert.equal(elements['build-details'].style.display, 'block');
assert.equal(elements['map-view'].style.display, 'block');
assert.equal(elements['toggle-details'].innerText, 'Hide details');
elements['vm-prefix'].value = 'DEMO';
elements['domain-name'].value = 'demo.lab.internal';
elements['netbios-name'].value = 'DEMO';
elements['member-count'].value = '4';
context.updateEnvironment();
assert.equal(elements['environment-summary'].innerText, 'DEMO / DEMO');
assert.equal(elements['map-dc'].innerText, 'DEMO-DC01');
assert.equal(elements['map-members'].innerText, 'DEMO-SRV01, DEMO-SRV02, DEMO-SRV03, DEMO-SRV04');
elements['vm-prefix'].value = 'LAB';
elements['domain-name'].value = 'corp.lab.internal';
elements['netbios-name'].value = 'CORP';
elements['member-count'].value = '2';
context.updateEnvironment();
context.setActivityExpanded(false);
context.startBuild();
assert.equal(elements['back-home'].disabled, true, 'Navigation must not suggest leaving an active build');
assert.equal(elements['file-ad'].innerText, 'Starting');
assert.equal(launches[0][0], 'C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe');
assert.match(launches[0][1], /^-NoProfile -WindowStyle Hidden -File "F:\\VMS\\Scenarios\\Invoke-LabScenario.ps1" -Scenario ad -RunId [a-f0-9-]{36}$/);
assert.equal(launches[0][3], 'runas');
assert.equal(launches[0][4], 0);
assert.doesNotMatch(launches[0][1], /Password|Force|Bypass/);
let directory = context.activeRun.directory;
assert.deepEqual(JSON.parse(content.get(directory + '\\request.json')), { domainName: 'corp.lab.internal', netBiosName: 'CORP', memberCount: 2, vmPrefix: 'LAB', dcIp: '172.16.0.5' });
const savedRunPath = 'F:\\VMS\\Scenarios\\Runs\\last-run.json';
assert.equal(JSON.parse(content.get(savedRunPath)).runId, directory.split('\\').at(-1));
assert.equal(elements['run-web'].disabled, true);
function updateState(overrides = {}) {
  const state = { status: 'running', percent: 33, activity: 'AD lab', message: 'Joining members', logs: ['Creating DC', 'Joining members'], prompt: null, supportsCancellation: true, ...overrides };
  content.set(context.activeRun.directory + '\\status.json', JSON.stringify(state));
  context.pollBuild();
}
context.runScenario('web');
assert.equal(launches.length, 1);
assert.match(elements.status.innerText, /already active/);
updateState();
assert.equal(elements['file-ad'].innerText, 'Running');
assert.equal(elements['file-web'].innerText, 'Ready', 'Only the running scenario should change its sidebar status');
assert.equal(elements['build-stage'].innerText, 'Prepare domain controller');
assert.deepEqual(elements['build-timeline'].children.map(item => item.className),
  ['timeline-step done', 'timeline-step done', 'timeline-step active', 'timeline-step pending', 'timeline-step pending', 'timeline-step pending']);
updateState({ activity: 'Starting', message: '  Last error: The credential is invalid.',
  stepIndex: 2, stepCount: 6, stepMessage: 'Preparing the domain controller',
  logs: ['Last error: The credential is invalid.'] });
assert.equal(elements['build-stage'].innerText, 'Prepare domain controller', 'A guest retry must not replace the current step');
assert.match(elements['build-alert'].innerText, /sign-in was not accepted.*password may be incorrect.*retrying/);
assert.equal(elements['build-alert'].style.display, 'block', 'Sign-in problems must remain visible with details collapsed');
assert.match(elements['build-log'].innerText, /The credential is invalid/);
updateState();
assert.equal(elements['build-progress'].style.width, '33%');
assert.equal(elements['build-percent-value'].innerText, '33%');
assert.equal(elements['build-percent-label'].innerText, 'Setup in progress');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-running');
updateState({ percent: -1 });
assert.ok(elements['build-timeline'].children.every(item => item.className === 'timeline-step pending'), 'Unknown progress must not invent completed steps');
assert.equal(elements['build-percent-value'].innerText, 'Working...');
assert.equal(elements['build-percent-label'].innerText, 'Setup in progress');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-neutral');
updateState({ percent: 37 });
assert.ok(elements['build-timeline'].children.every(item => item.className === 'timeline-step pending'), 'Unrecognized percentages must not be rounded into completed steps');
updateState({ percent: 100 });
assert.equal(elements['build-timeline'].children.at(-1).className, 'timeline-step active', 'The final step stays active until success is confirmed');
assert.equal(elements['build-progress'].className, 'progress-fill', 'A running build must not show success');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-running');
assert.match(elements['build-log'].innerText, /Creating DC\r\nJoining members/);
assert.equal(elements['build-details'].style.display, 'none', 'Polling must not expand hidden details');
assert.equal(elements['build-monitor'].style.display, 'block');
context.chooseDetailsTab('activity');
assert.equal(elements['activity-view'].style.display, 'block');
assert.equal(elements['map-view'].style.display, 'none');
assert.equal(elements['toggle-details']['aria-expanded'], 'true');
assert.match(elements['build-log'].innerText, /Joining members/);
context.setActivityExpanded(false);
updateState({ updatedAt: new Date(Date.now() - 180000).toISOString() });
assert.match(elements.status.innerText, /over two minutes old/);
updateState({ updatedAt: new Date().toISOString() });
assert.equal(elements.status.style.display, 'none', 'Routine output must not duplicate the monitor');
updateState({ status: 'waiting', prompt: { id: 'prompt-1', text: 'Type yes to continue' } });
assert.equal(elements['file-ad'].innerText, 'Needs confirmation');
assert.equal(elements['build-percent-label'].innerText, 'Waiting for confirmation');
assert.equal(elements['build-timeline'].children[2].children[2].innerText, 'Waiting for confirmation');
assert.equal(elements['prompt-panel'].style.display, 'block');
assert.equal(elements['build-details'].style.display, 'none', 'Confirmations remain outside collapsed details');
elements['prompt-value'].value = 'yes';
context.sendResponse();
assert.deepEqual(JSON.parse(content.get(directory + '\\response.json')), { id: 'prompt-1', value: 'yes' });
assert.equal(elements['send-response'].disabled, true);
context.activeRun.started = Date.parse('2025-01-01T00:00:00.000Z');
updateState({ status: 'completed', percent: 100, message: 'Done', updatedAt: '2025-01-01T01:02:03.1234567Z' });
assert.equal(elements['build-elapsed'].innerText, 'Duration: 1h 2m 3s');
assert.equal(elements['build-step-count'].innerText, '6 of 6 steps completed');
assert.equal(elements['file-ad'].innerText, 'Completed', 'Prerequisite refresh must not erase the terminal sidebar status');
assert.equal(elements['build-progress'].className, 'progress-fill progress-success');
assert.equal(elements['build-percent-value'].innerText, '100%');
assert.equal(elements['build-percent-label'].innerText, 'Setup completed');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-success');
assert.equal(context.activeRun, null);
assert.equal(timer, null);
assert.equal(elements['build-stage'].innerText, 'Your lab is ready.');
assert.ok(elements['build-timeline'].children.every(item => item.className === 'timeline-step done'));
assert.equal(elements['build-run-folder'].innerText, directory);
context.runScenario('web');
context.startBuild();
assert.match(launches[1][1], / -Scenario web -RunId /);
updateState({ percent: 28 });
assert.equal(elements['build-timeline'].children[2].className, 'timeline-step active');
assert.equal(elements['build-timeline'].children[2].children[1].innerText, 'Create and join web server', 'The SQL guest must precede the web guest in the real timeline');
content.set(context.activeRun.directory + '\\failure.json', JSON.stringify({
  status: 'failed', percent: -1, activity: 'web', message: 'SQL install failed', logs: ['Primary status could not be published'], prompt: null
}));
context.pollBuild();
assert.equal(elements['file-web'].innerText, 'Failed');
assert.equal(elements['build-stage'].innerText, 'Setup could not finish.');
assert.match(elements['build-alert'].innerText, /SQL install failed/);
assert.equal(elements['build-alert'].className, 'build-alert failed');
assert.ok(elements['build-timeline'].children.every(item => item.className === 'timeline-step pending'), 'A startup failure must not invent a failed scenario step');
assert.equal(elements['build-progress'].className, 'progress-fill progress-indeterminate progress-failed');
assert.equal(elements['build-percent-value'].innerText, 'Unavailable');
assert.equal(elements['build-percent-label'].innerText, 'Setup failed');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-failed');
context.runScenario('arc');
context.startBuild();
assert.equal(launches[2][0], 'C:\\Program Files\\PowerShell\\7\\pwsh.exe');
assert.match(launches[2][1], / -Scenario arc -RunId /);
assert.deepEqual(JSON.parse(content.get(context.activeRun.directory + '\\request.json')), { vmPrefix: 'LAB' });
assert.equal(closed, true);
assert.equal(context.arcArguments(new context.ActiveXObject('Scripting.FileSystemObject')), ' -UseManagedIdentity');
updateState({ percent: -1, stepIndex: 2, stepCount: 4, stepMessage: 'Connecting guests to Azure Arc' });
assert.equal(elements['build-stage'].innerText, 'Connect guests to Azure Arc');
assert.equal(elements['build-timeline'].children[2].className, 'timeline-step active');
assert.equal(elements['build-timeline'].children.filter(item => item.className === 'timeline-step done').length, 2);
assert.equal(elements['build-percent-value'].innerText, 'Working...', 'Arc step boundaries must not imply an overall percentage');
updateState({ percent: -1, stepIndex: 3, stepCount: 4, stepMessage: 'Verifying Azure connections' });
assert.equal(elements['build-timeline'].children.length, 4);
assert.equal(elements['build-timeline'].children[3].children[1].innerText, 'Verify Azure connections');
assert.equal(elements['build-timeline'].children[3].className, 'timeline-step active');
assert.equal(elements['build-timeline'].children.filter(item => item.className === 'timeline-step done').length, 3);
updateState({ status: 'cancelled', message: 'Credential dialog cancelled' });
assert.equal(elements['file-arc'].innerText, 'Cancelled');
assert.equal(elements['build-percent-label'].innerText, 'Setup cancelled');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-neutral');
assert.equal(elements['build-stage'].innerText, 'Setup cancelled.');
assert.match(elements['build-alert'].innerText, /Credential dialog cancelled/);
identity = false;
assert.equal(context.arcArguments(new context.ActiveXObject('Scripting.FileSystemObject')), '');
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
assert.equal(context.activeRun, null);
assert.equal(content.has(savedRunPath), false);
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
for (const invalidPrefix of ['', 'TENLETTERS', 'bad;', '-LAB', 'LAB-']) {
  elements['vm-prefix'].value = invalidPrefix;
  context.startBuild();
  assert.equal(launches.length, beforeValidation);
  assert.match(elements.status.innerText, /VM prefix/);
}
elements['vm-prefix'].value = ' demo ';
elements['dc-ip'].value = '172.16.0.6';
assert.deepEqual(JSON.parse(JSON.stringify(context.buildOptions('ad'))), {
  domainName: 'corp.lab.internal', netBiosName: 'CORP', memberCount: 2, vmPrefix: 'DEMO', dcIp: '172.16.0.6'
});
const dcInput = source.match(/<input id="dc-ip"[^>]*maxlength="(\d+)"/);
assert.ok(dcInput && Number(dcInput[1]) >= '172.16.0.254'.length, 'DC IP input must permit a three-digit last octet');
for (const validIp of ['172.16.0.2', '172.16.0.9', '172.16.0.101', '172.16.0.150', '172.16.0.199', '172.16.0.200', '172.16.0.249', '172.16.0.250', '172.16.0.254']) {
  elements['dc-ip'].value = validIp;
  assert.equal(context.buildOptions('ad').dcIp, validIp);
  assert.equal(context.buildOptions('web').dcIp, validIp);
}
for (const invalidIp of ['172.16.0.0', '172.16.0.1', '172.16.0.10', '172.16.0.50', '172.16.0.100', '172.16.0.255', '172.16.0.256', '172.16.1.6', '172.16.0.06']) {
  elements['dc-ip'].value = invalidIp;
  assert.throws(() => context.buildOptions('web'), /unique DC IP/);
}
elements['dc-ip'].value = '172.16.0.5';
elements['vm-prefix'].value = 'LAB';
for (const id of ['run-client', 'file-client', 'step-client', 'guide-client', 'client-field', 'client-count']) {
  assert.ok(source.includes(`id="${id}"`), `Missing client element: ${id}`);
}
context.runScenario('client');
assert.equal(elements['client-field'].style.display, 'inline-block');
assert.equal(elements['platform-name'].innerText, 'Windows 11 Enterprise');
elements['client-count'].value = '2';
assert.deepEqual(JSON.parse(JSON.stringify(context.buildOptions('client'))), {
  domainName: 'corp.lab.internal', netBiosName: 'CORP', clientCount: 2, vmPrefix: 'LAB', dcIp: '172.16.0.5'
});
for (const invalid of ['0', '3', '1.5', '']) {
  elements['client-count'].value = invalid;
  assert.throws(() => context.buildOptions('client'), /one or two/);
}
elements['client-count'].value = '2';
context.startBuild();
assert.match(confirmationMessage, /downloads the Windows 11 Enterprise evaluation ISO/);
assert.equal(JSON.parse(content.get(context.activeRun.directory + '\\request.json')).clientCount, 2);
updateState({ status: 'completed', percent: 100 });
context.runScenario('arc');
assert.equal(elements['environment-summary'].innerText, 'LAB / All matching VMs');
assert.equal(elements['domain-summary'].innerText, 'All VM names beginning LAB-; must be running');
assert.deepEqual(JSON.parse(JSON.stringify(context.buildOptions('arc'))), { vmPrefix: 'LAB' });
elements['arc-target-mode'].value = 'explicit';
context.updateArcTarget();
assert.equal(elements['vm-prefix'].disabled, true);
assert.equal(elements['arc-explicit-field'].style.display, 'block');
elements['arc-vm-names'].value = ' DEMO-SRV01, OTHER-WEB01 ';
assert.deepEqual(JSON.parse(JSON.stringify(context.buildOptions('arc'))), { vmNames: ['DEMO-SRV01', 'OTHER-WEB01'] });
context.startBuild();
assert.deepEqual(JSON.parse(content.get(context.activeRun.directory + '\\request.json')), { vmNames: ['DEMO-SRV01', 'OTHER-WEB01'] });
updateState({ status: 'completed', percent: 100 });
for (const invalidNames of ['', 'LAB-*', 'LAB-SRV01,lab-srv01', 'LAB-SRV01,', 'SERVER-NAME-LONGER']) {
  elements['arc-vm-names'].value = invalidNames;
  assert.throws(() => context.buildOptions('arc'), /VM name|VM names/);
}
elements['arc-target-mode'].value = 'prefix';
context.runScenario('ad');
const beforeWriteFailure = launches.length;
writeError = true;
context.startBuild();
assert.equal(launches.length, beforeWriteFailure);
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
context.runScenario('arc');
context.startBuild();
const reconnectDirectory = context.activeRun.directory;
const reconnectLaunches = launches.length;
updateState({ status: 'waiting', percent: -1, activity: 'Arc', message: 'Confirm guests', logs: ['Servers: LAB-SRV01, LAB-SRV02'], prompt: { id: 'reconnect-prompt', text: 'Type yes to continue' } });
const savedBeforeClose = content.get(savedRunPath);
let closePrevented = false;
const closingEvent = { preventDefault() { closePrevented = true; } };
assert.match(context.warnBeforeClose(closingEvent), /still active/);
assert.equal(closePrevented, true);
assert.match(closingEvent.returnValue, /Reopen the launcher to reconnect/);
assert.equal(content.get(savedRunPath), savedBeforeClose);
assert.equal(context.activeRun.directory, reconnectDirectory);
assert.match(source, /onbeforeunload="return warnBeforeClose\(event\)"/);

timer = null;
vm.runInContext(script, context);
context.initialize();
assert.equal(context.activeRun.directory, reconnectDirectory);
assert.equal(context.selectedScenario, 'arc');
assert.equal(launches.length, reconnectLaunches);
assert.equal(elements['build-panel'].style.display, 'block');
assert.equal(elements['build-details'].style.display, 'none');
assert.equal(elements['environment-summary'].innerText, 'Recorded build');
assert.equal(elements['environment-map'].style.display, 'none', 'A restored run must not show another environment from the form defaults');
assert.equal(elements['run-ad'].disabled, true);
assert.equal(elements['step-ad'].disabled, true, 'Journey navigation must enforce Bootstrap prerequisites');
assert.equal(elements['prompt-panel'].style.display, 'block');
assert.equal(context.currentPrompt.id, 'reconnect-prompt');
assert.equal(elements['file-arc'].innerText, 'Needs confirmation', 'Reopening must restore the latest reported sidebar status');
assert.match(elements['build-log'].innerText, /LAB-SRV01, LAB-SRV02/);
elements['prompt-value'].value = 'yes';
context.sendResponse();
assert.deepEqual(JSON.parse(content.get(reconnectDirectory + '\\response.json')), { id: 'reconnect-prompt', value: 'yes' });
updateState({ updatedAt: new Date(Date.now() - 180000).toISOString() });
assert.match(elements.status.innerText, /over two minutes old/);
assert.equal(launches.length, reconnectLaunches);
content.set(reconnectDirectory + '\\status.json', JSON.stringify({
  status: 'completed', percent: 100, activity: 'Arc', message: 'Done after reconnect', logs: ['Finished while launcher was closed'], prompt: null
}));
timer = null;
vm.runInContext(script, context);
context.initialize();
assert.equal(context.activeRun, null);
assert.equal(elements['run-ad'].disabled, false);
assert.equal(elements['start-build'].disabled, true);
assert.equal(context.selectedScenario, null);
assert.equal(elements['build-stage'].innerText, 'Your Azure connections are ready.');
assert.ok(elements['build-timeline'].children.every(item => item.className === 'timeline-step done'));
assert.equal(launches.length, reconnectLaunches);
const completedClosingEvent = {};
assert.equal(context.warnBeforeClose(completedClosingEvent), undefined);
assert.equal(completedClosingEvent.returnValue, undefined);
const validSavedRecord = content.get(savedRunPath);
content.set(savedRunPath, JSON.stringify({ runId: '..\\..\\outside', scenario: 'ad', started: Date.now() }));
context.initialize();
assert.match(elements.status.innerText, /Invalid saved build record/);
assert.equal(elements['run-ad'].disabled, true);
assert.equal(context.activeRun, null);
assert.equal(launches.length, reconnectLaunches);
content.set(savedRunPath, validSavedRecord);
context.initialize();
const activeRunPath = 'F:\\VMS\\Scenarios\\Runs\\active-run.json';
const ownerRecord = { runId: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', scenario: 'ad', started: Date.now() };
const ownerDirectory = 'F:\\VMS\\Scenarios\\Runs\\' + ownerRecord.runId;
const ownerState = { status: 'running', percent: 33, activity: 'Active Directory lab', message: 'Building DC', logs: ['Original AD build'], prompt: null };
content.set(activeRunPath, JSON.stringify(ownerRecord));
content.set(ownerDirectory + '\\status.json', JSON.stringify(ownerState));
context.runScenario('web');
context.startBuild();
assert.equal(context.activeRun.directory, ownerDirectory);
assert.equal(launches.length, reconnectLaunches);
assert.match(elements['setup-note'].innerText, /already active/);
assert.equal(JSON.parse(content.get(savedRunPath)).runId, ownerRecord.runId);
content.delete(activeRunPath);
updateState({ status: 'completed', percent: 100 });

context.runScenario('web');
onLaunch = () => {
  content.set(activeRunPath, JSON.stringify(ownerRecord));
  content.set(ownerDirectory + '\\status.json', JSON.stringify(ownerState));
  content.set(context.activeRun.directory + '\\status.json', JSON.stringify({
    status: 'failed', percent: -1, activity: 'web', message: 'Another lab scenario is already running on this host.',
    logs: ['Rejected second attempt'], prompt: null, blockedByActiveRun: true
  }));
};
context.startBuild();
onLaunch = null;
assert.equal(launches.length, reconnectLaunches + 1);
assert.equal(context.activeRun.directory, ownerDirectory);
assert.match(elements['setup-note'].innerText, /second build was rejected/);
content.set(savedRunPath, validSavedRecord);
timer = null;
vm.runInContext(script, context);
context.initialize();
assert.equal(context.activeRun.directory, ownerDirectory);
assert.equal(JSON.parse(content.get(savedRunPath)).runId, ownerRecord.runId);
assert.equal(launches.length, reconnectLaunches + 1);
content.delete(activeRunPath);
content.set(ownerDirectory + '\\status.json', JSON.stringify({ ...ownerState, status: 'completed', percent: 100, message: 'Original build completed' }));
timer = null;
vm.runInContext(script, context);
context.initialize();
assert.equal(context.activeRun, null);
assert.equal(elements['build-stage'].innerText, 'Your lab is ready.');
missingFile = 'F:\\VMS\\Templates\\WS2025-Base.vhdx';
context.initialize(false);
assert.equal(elements['run-ad'].disabled, true);
assert.equal(elements['run-web'].disabled, true);
assert.equal(elements['run-bootstrap'].disabled, false);
assert.match(elements['file-ad'].innerText, /Bootstrap lab first/);
context.runScenario('bootstrap');
assert.equal(elements['setup-fields'].style.display, 'none');
assert.equal(elements['start-build'].innerText, 'Start Bootstrap');
context.startBuild();
assert.match(launches.at(-1)[1], / -Scenario bootstrap -RunId /);
assert.deepEqual(JSON.parse(content.get(context.activeRun.directory + '\\request.json')), {});
assert.match(confirmationMessage, /no lab password/);
assert.match(elements['build-stage'].innerText, /no password is required/);
assert.equal(elements['build-percent-value'].innerText, 'Working...');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-neutral');
const bootstrapLaunches = launches.length;
const bootstrapDirectory = context.activeRun.directory;
content.set(bootstrapDirectory + '\\status.json', JSON.stringify({
  status: 'running', percent: 33, activity: 'Lab bootstrap', message: 'Preparing base disk', logs: ['ISO downloaded'], prompt: null
}));
vm.runInContext(script, context);
context.initialize();
assert.equal(context.activeRun.directory, bootstrapDirectory);
assert.equal(elements['file-bootstrap'].innerText, 'Running');
assert.equal(launches.length, bootstrapLaunches);
assert.deepEqual(elements['build-timeline'].children.map(item => item.className),
  ['timeline-step done', 'timeline-step active', 'timeline-step pending'], 'Reconnection must restore verified Bootstrap step boundaries');
missingFile = '';
updateState({ status: 'completed', percent: 100, activity: 'Lab bootstrap', message: 'Bootstrap complete' });
assert.equal(elements['run-ad'].disabled, false);
assert.equal(elements['run-web'].disabled, false);
context.runScenario('bootstrap');
assert.equal(elements['start-build'].disabled, true, 'Existing files must not start Bootstrap again');
const launchesBeforeExistingFiles = launches.length;
context.startBuild();
assert.equal(launches.length, launchesBeforeExistingFiles);
assert.match(elements.status.innerText, /already exist.*Nothing was started/);
missingFile = 'F:\\VMS\\ISO\\WindowsServer2025Eval.iso';
context.runScenario('bootstrap');
assert.equal(elements['start-build'].disabled, false);
context.startBuild();
missingFile = '';
updateState({ status: 'failed', percent: 66, activity: 'Lab bootstrap', message: 'Base disk verification failed' });
assert.equal(elements['file-bootstrap'].innerText, 'Failed');
assert.equal(elements['bootstrap-state'].innerText, 'Needs attention');
assert.equal(elements['build-progress'].className, 'progress-fill progress-failed');
assert.equal(elements['build-progress'].style.width, '66%');
assert.equal(elements['build-percent-value'].innerText, '66%');
assert.equal(elements['build-percent-label'].innerText, 'Setup failed');
assert.equal(elements['build-percent'].className, 'progress-badge progress-badge-failed');
assert.equal(elements['build-timeline'].children[2].className, 'timeline-step failed');
assert.equal(elements['build-timeline'].children.filter(item => item.className === 'timeline-step done').length, 2);
assert.equal(elements['build-alert'].innerText, 'Base disk verification failed');
assert.equal(elements['build-alert'].style.display, 'block');
assert.equal(elements['build-details'].style.display, 'none');
context.runScenario('ad');
context.startBuild();
updateState({ stepIndex: 2, stepCount: 7, stepMessage: 'Mismatched steps' });
context.pollBuild(); context.pollBuild();
assert.match(elements.status.innerText, /invalid setup steps/);
updateState({ status: 'completed', percent: 33 });
context.pollBuild(); context.pollBuild();
assert.match(elements.status.innerText, /invalid status record/);
assert.notEqual(context.activeRun, null, 'Inconsistent completion must not unlock a second build');
updateState({ status: 'completed', percent: 100 });
context.runScenario('ad');
context.startBuild();
updateState({ status: 'failed', percent: 100, stepIndex: 6, stepCount: 6, stepMessage: 'The lab is ready', message: 'Runner could not finish' });
assert.equal(elements['build-timeline'].children.at(-1).children[2].innerText, 'Completion not confirmed', 'A final runner failure must not claim that the last scenario step itself failed');
assert.equal(elements['build-progress'].className, 'progress-fill progress-failed');
assert.equal(elements['build-alert'].innerText, 'Runner could not finish');
assert.equal(elements['build-disk-hint'].style.display, 'block');

const idleCloses = windowCloses;
context.showExitDialog();
assert.equal(windowCloses, idleCloses + 1, 'Idle exit closes directly');
context.exitApproved = false;
context.runScenario('ad');
context.startBuild();
let exitDirectory = context.activeRun.directory;
const exitLaunchCount = launches.length;
const exitButton = context.document.getElementById('exit-button');
exitButton.focus();
context.showExitDialog();
assert.equal(elements['exit-stop'].disabled, true, 'Do not promise a stop before a capable runner reports in');
assert.match(elements['exit-message'].innerText, /Waiting for runner status.*native credential or sign-in/);
context.requestStopAndExit();
assert.equal(content.has(exitDirectory + '\\cancel.json'), false);
assert.equal(windowCloses, idleCloses + 1);
let prevented = false;
context.exitDialogKeydown({ keyCode: 27, preventDefault() { prevented = true; } });
assert.equal(prevented, true);
assert.equal(context.document.activeElement, exitButton, 'Escape restores focus');
assert.equal(elements['exit-overlay'].style.display, 'none');

content.set(exitDirectory + '\\status.json', JSON.stringify({
  status: 'running', percent: 33, activity: 'Legacy', message: 'Running', logs: []
}));
context.pollBuild();
context.showExitDialog();
assert.equal(elements['exit-stop'].disabled, true);
assert.match(elements['exit-message'].innerText, /did not report cancellation support/);
context.requestStopAndExit();
assert.equal(content.has(exitDirectory + '\\cancel.json'), false, 'Legacy runners must not receive unsupported stops');
context.keepRunningAndExit();
assert.equal(windowCloses, idleCloses + 2);
assert.equal(context.warnBeforeClose({}), undefined, 'Explicit keep-running exit bypasses native warning');
assert.equal(launches.length, exitLaunchCount);
assert.equal(content.has(savedRunPath), true);
context.exitApproved = false;
context.dismissExitDialog();
updateState({ status: 'waiting', percent: 33 });
context.showExitDialog();
assert.equal(elements['exit-stop'].disabled, false);
assert.equal(context.document.activeElement, elements['exit-stop']);
context.exitDialogKeydown({ keyCode: 9, shiftKey: true, preventDefault() {} });
assert.equal(context.document.activeElement, elements['exit-cancel'], 'Shift-Tab wraps inside the dialog');
context.dismissExitDialog();
assert.equal(content.has(exitDirectory + '\\cancel.json'), false);
assert.equal(windowCloses, idleCloses + 2);

context.showExitDialog();
writeEvents = [];
context.requestStopAndExit();
const cancelFile = exitDirectory + '\\cancel.json';
const cancelTmp = cancelFile + '.tmp';
assert.deepEqual(writeEvents, [['write', cancelTmp], ['close', cancelTmp], ['move', cancelTmp, cancelFile]]);
assert.deepEqual(JSON.parse(content.get(cancelFile)), { runId: context.activeRun.runId });
assert.equal(content.has(cancelTmp), false);
assert.equal(windowCloses, idleCloses + 2, 'A request is not runner acknowledgement');
assert.equal(elements['file-ad'].innerText, 'Stopping');
assert.equal(elements['build-percent-label'].innerText, 'Stop requested');
assert.equal(elements['exit-keep-running'].style.display, 'none');
assert.match(elements['exit-message'].innerText, /does not undo the stop request/);
updateState({ status: 'stopping', percent: 33 });
assert.equal(elements['build-stage'].innerText, 'Stopping setup...');
assert.equal(elements['build-timeline'].children[2].children[2].innerText, 'Stop requested');
assert.equal(windowCloses, idleCloses + 2);
updateState({ status: 'cancelled', percent: 33, message: 'Cancelled' });
assert.equal(windowCloses, idleCloses + 3, 'Close only after terminal acknowledgement');
assert.equal(launches.length, exitLaunchCount);
context.exitApproved = false;

context.runScenario('ad');
context.startBuild();
exitDirectory = context.activeRun.directory;
updateState({ status: 'starting', percent: -1 });
context.showExitDialog();
writeError = true;
context.requestStopAndExit();
writeError = false;
assert.match(elements['exit-message'].innerText, /Could not request a stop.*Disk write failed/);
assert.equal(content.has(exitDirectory + '\\cancel.json'), false);
moveError = true;
context.requestStopAndExit();
moveError = false;
assert.match(elements['exit-message'].innerText, /Could not request a stop.*Move failed/);
assert.equal(content.has(exitDirectory + '\\cancel.json'), false);
assert.notEqual(context.activeRun, null);
context.requestStopAndExit();
assert.equal(content.has(exitDirectory + '\\cancel.json'), true);
context.dismissExitDialog();
assert.equal(content.has(exitDirectory + '\\cancel.json'), true, 'Keeping launcher open cannot undo the request');
updateState({ status: 'cancelled', message: 'Cancelled' });
assert.equal(windowCloses, idleCloses + 3, 'Dismissing after stop cancels automatic exit');

context.runScenario('ad');
context.startBuild();
updateState({ status: 'running' });
context.showExitDialog();
context.requestStopAndExit();
updateState({ status: 'failed', message: 'Runner failed while stopping' });
assert.equal(windowCloses, idleCloses + 3);
assert.equal(elements['exit-overlay'].style.display, 'none');
assert.equal(elements['build-alert'].innerText, 'Runner failed while stopping');
assert.equal(elements['build-alert'].style.display, 'block');

context.runScenario('ad');
context.startBuild();
updateState({ supportsCancellation: 'yes' });
context.pollBuild(); context.pollBuild();
assert.match(elements.status.innerText, /invalid status record/, 'Optional capability must be boolean');
context.showExitDialog();
assert.equal(elements['exit-stop'].disabled, true);
context.dismissExitDialog();
updateState({ status: 'failed', message: '' });
assert.match(elements['build-alert'].innerText, /runner reported failure/i);
assert.equal(elements['build-alert'].style.display, 'block');

context.runScenario('ad');
context.startBuild();
exitDirectory = context.activeRun.directory;
updateState({ status: 'waiting' });
context.showExitDialog();
context.requestStopAndExit();
const stopRunId = context.activeRun.runId;
vm.runInContext(script, context);
context.initialize();
assert.equal(context.activeRun.runId, stopRunId);
assert.equal(elements['file-ad'].innerText, 'Stopping', 'Queued cancellation survives reconnect');
assert.equal(elements['build-percent-label'].innerText, 'Stop requested');
context.showExitDialog();
assert.equal(elements['exit-stop'].style.display, 'none');
assert.equal(elements['exit-keep-running'].style.display, 'none');
context.dismissExitDialog();
updateState({ status: 'stopping', percent: 33 });
assert.equal(elements['file-ad'].innerText, 'Stopping');
updateState({ status: 'completed', percent: 100 });
assert.equal(windowCloses, idleCloses + 3, 'Reconnect does not silently opt into closing');

context.runScenario('ad');
context.startBuild();
updateState({ status: 'running' });
context.showExitDialog();
context.requestStopAndExit();
updateState({ status: 'completed', percent: 100 });
assert.equal(windowCloses, idleCloses + 4, 'Completion racing with stop also acknowledges termination');

context.exitApproved = false;
context.runScenario('ad');
context.startBuild();
exitDirectory = context.activeRun.directory;
const restoredId = context.activeRun.runId;
content.set(exitDirectory + '\\cancel.json', JSON.stringify({ runId: restoredId }));
vm.runInContext(script, context);
context.initialize();
assert.equal(context.activeRun.stopQueued, false, 'A request alone does not establish runner capability');
context.showExitDialog();
assert.match(elements['exit-message'].innerText, /not confirmed cancellation support/);
assert.equal(elements['exit-keep-running'].style.display, 'none');
context.dismissExitDialog();
updateState({ status: 'starting', percent: -1 });
assert.equal(elements['file-ad'].innerText, 'Stopping');
assert.equal(context.activeRun.stopQueued, true);
updateState({ status: 'cancelled', message: 'Cancelled' });

context.runScenario('ad');
context.startBuild();
updateState({ status: 'stopping' });
assert.equal(elements['file-ad'].innerText, 'Stopping', 'Runner stopping is recognized without a local request');
context.showExitDialog();
assert.equal(elements['exit-keep-running'].style.display, 'none');
context.dismissExitDialog();
updateState({ status: 'cancelled', message: 'Cancelled' });

context.runScenario('ad');
context.startBuild();
const waitingDirectory = context.activeRun.directory;
const closeBeforeRearm = windowCloses;
const waitingState = {
  status: 'waiting', prompt: { id: 'stop-prompt', text: 'Type yes' }, percent: 33,
  activity: 'AD lab', message: 'Waiting', logs: [], supportsCancellation: true
};
updateState(waitingState);
assert.equal(elements['prompt-panel'].style.display, 'block');
elements['prompt-value'].value = 'yes';
context.showExitDialog();
context.requestStopAndExit();
assert.equal(elements['exit-when-stopped'].style.display, 'none', 'A newly requested stop already has automatic exit armed');
assert.equal(elements['prompt-panel'].style.display, 'none');
assert.equal(elements['send-response'].disabled, true);
assert.equal(elements['prompt-value'].value, '');
assert.equal(context.currentPrompt, null);
context.dismissExitDialog();
context.pollBuild();
assert.equal(elements['prompt-panel'].style.display, 'none', 'A stale waiting status must not restore a prompt after stop');
assert.equal(context.currentPrompt, null);
context.currentPrompt = { id: 'stale', text: 'Old confirmation' };
elements['prompt-value'].value = 'yes';
context.sendResponse();
assert.equal(content.has(waitingDirectory + '\\response.json'), false, 'Stale sends must be blocked while stopping');
assert.equal(context.currentPrompt, null);
assert.equal(content.has(waitingDirectory + '\\cancel.json'), true);

context.showExitDialog();
assert.equal(context.exitAfterStop, false, 'Reopening does not re-arm automatic exit');
assert.equal(elements['exit-when-stopped'].style.display, 'inline-block');
assert.match(elements['exit-message'].innerText, /Choose Exit when stopped/);
assert.equal(context.document.activeElement, elements['exit-cancel']);
context.exitDialogKeydown({ keyCode: 9, preventDefault() {} });
assert.equal(context.document.activeElement, elements['exit-when-stopped'], 'Tab cycles over visible post-stop actions');
context.exitDialogKeydown({ keyCode: 9, shiftKey: true, preventDefault() {} });
assert.equal(context.document.activeElement, elements['exit-cancel']);
context.dismissExitDialog();
assert.equal(context.exitAfterStop, false);
context.showExitDialog();
const writesBeforeRearm = writeEvents.length;
const cancellationBeforeRearm = content.get(waitingDirectory + '\\cancel.json');
context.exitWhenStopped();
assert.equal(context.exitAfterStop, true);
assert.equal(writeEvents.length, writesBeforeRearm, 'Re-arming must not rewrite the cancellation file');
assert.equal(content.get(waitingDirectory + '\\cancel.json'), cancellationBeforeRearm);
assert.equal(elements['exit-when-stopped'].style.display, 'none');
assert.equal(context.document.activeElement, elements['exit-cancel']);
context.exitDialogKeydown({ keyCode: 9, preventDefault() {} });
assert.equal(context.document.activeElement, elements['exit-cancel'], 'Only the keep-open action remains after re-arming');
context.exitDialogKeydown({ keyCode: 27, preventDefault() {} });
assert.equal(context.exitAfterStop, false, 'Escape after re-arming keeps the launcher open without undoing stop');
assert.equal(content.get(waitingDirectory + '\\cancel.json'), cancellationBeforeRearm);
context.showExitDialog();
context.exitWhenStopped();
assert.equal(writeEvents.length, writesBeforeRearm);
assert.equal(windowCloses, closeBeforeRearm);
updateState({ status: 'failed', message: 'Stop failed' });
assert.equal(windowCloses, closeBeforeRearm, 'Re-armed exit still stays open on failure');
assert.equal(elements['build-alert'].innerText, 'Stop failed');

context.runScenario('ad');
context.startBuild();
updateState({ status: 'waiting', prompt: { id: 'stop-prompt-2', text: 'Confirm' } });
context.showExitDialog();
context.requestStopAndExit();
context.dismissExitDialog();
context.showExitDialog();
context.exitWhenStopped();
updateState({ status: 'cancelled', message: 'Cancelled' });
assert.equal(windowCloses, closeBeforeRearm + 1, 'Explicit re-arm exits after terminal acknowledgement');

context.exitApproved = false;
context.runScenario('ad');
context.startBuild();
updateState({ status: 'waiting', prompt: { id: 'external-stop', text: 'Confirm' } });
const externalDirectory = context.activeRun.directory;
elements['prompt-value'].value = 'yes';
content.set(externalDirectory + '\\cancel.json', JSON.stringify({ runId: context.activeRun.runId }));
context.sendResponse();
assert.equal(content.has(externalDirectory + '\\response.json'), false, 'Check for an externally queued stop before sending');
assert.equal(elements['prompt-panel'].style.display, 'none');
updateState({ status: 'cancelled', message: 'Cancelled' });
context.activeRun = { started: Date.parse('2025-01-01T00:00:00.000Z') };
context.updateElapsed(Date.parse('2025-01-01T01:02:03.000Z'), false);
assert.equal(elements['build-elapsed'].innerText, 'Elapsed: 1h 2m 3s');
context.updateElapsed(Date.parse('2025-01-01T01:02:03.000Z'), true);
assert.equal(elements['build-elapsed'].innerText, 'Duration: 1h 2m 3s');
context.updateElapsed(NaN, true);
assert.equal(elements['build-elapsed'].innerText, 'Duration unavailable');
context.activeRun = null;
console.log('PASS: elapsed time and terminal duration report unavailable timestamps honestly');
assert.match(source, /state-stopping[\s\S]*display: block/, 'Compact navigation retains recorded stop status');
console.log('PASS: exit confirmation, capability gating, atomic stop, acknowledgement, failure and reconnect');
console.log('PASS: hidden fixed runner commands, setup options, progress, prompts, terminal states, and explicit errors');
console.log('PASS: 32-bit HTA resolves native PowerShell and reports exact missing prerequisites');
console.log('PASS: reopening restores progress and pending prompts without a new runner; close warnings and saved IDs are guarded');
console.log('PASS: active owner takes priority over a rejected attempt and remains recoverable after completion');
console.log('PASS: Bootstrap gates AD/IIS until the base exists, reconnects without relaunching, and colors terminal outcomes');
console.log('PASS: navigation and configured maps follow settings; collapsed activity keeps updates and confirmations visible');
console.log('PASS: truthful connected timeline, stable step headings, visible retry/errors, Arc boundaries, and restored/unknown progress');
console.log('PASS: sidebar follows starting, running, confirmation, terminal, and reconnected scenario states');

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../scenarios/Deploy-WebSqlScenario.ps1'), 'utf8');
const app = source.match(/\$app = @'\r?\n([\s\S]*?)\r?\n'@/)[1];
const script = app.match(/<script>([\s\S]*?)<\/script>/)[1];
function element(dataset = {}) {
  return {
    dataset, attributes: {}, listeners: {}, value: '', textContent: '', hidden: false,
    addEventListener(name, callback) { this.listeners[name] = callback; },
    setAttribute(name, value) { this.attributes[name] = value; },
    focus() { this.focused = true; },
    scrollIntoView(options) { this.scrollBehavior = options.behavior; }
  };
}
const elements = { NoteInput: element(), count: element(), office: element(), RequestForm: element() };
elements.NoteInput.value = 'A previous request';
const filters = ['all', 'plant', 'protein'].map(filter => element({ filter }));
const meals = ['plant', 'protein', 'plant'].map(category => element({ category }));
const choices = ['Mediterranean bowl', 'Lemon herb chicken', 'Roasted garden bowl'].map(meal => element({ meal }));
let reducedMotion = false;
vm.runInNewContext(script, {
  document: {
    getElementById(id) { assert.ok(elements[id], `Unexpected control: ${id}`); return elements[id]; },
    querySelectorAll(selector) {
      const matches = { '.filter': filters, '.meal': meals, '.choose': choices };
      assert.ok(matches[selector], `Unexpected selector: ${selector}`);
      return matches[selector];
    }
  },
  matchMedia() { return { matches: reducedMotion }; }
});

assert.equal(elements.count.textContent, '18 / 200');
elements.NoteInput.value = 'x'.repeat(200);
elements.NoteInput.listeners.input();
assert.equal(elements.count.textContent, '200 / 200');
elements.NoteInput.value = '';
elements.NoteInput.listeners.input();
assert.equal(elements.count.textContent, '0 / 200');
console.log('PASS: request count reflects postback text, the input limit, and empty input');

filters[1].listeners.click();
assert.deepEqual(meals.map(meal => meal.hidden), [false, true, false]);
assert.deepEqual(filters.map(filter => filter.attributes['aria-pressed']), ['false', 'true', 'false']);
filters[2].listeners.click();
assert.deepEqual(meals.map(meal => meal.hidden), [true, false, true]);
filters[0].listeners.click();
assert.ok(meals.every(meal => !meal.hidden));
console.log('PASS: meal filters hide the correct cards and restore all meals');

for (const choice of choices) {
  choice.listeners.click();
  assert.equal(elements.NoteInput.value, `I'd like the ${choice.dataset.meal} for our team lunch.`);
  assert.equal(elements.count.textContent, `${elements.NoteInput.value.length} / 200`);
  assert.ok(elements.NoteInput.focused);
  assert.equal(elements.office.scrollBehavior, 'smooth');
}
reducedMotion = true;
choices[0].listeners.click();
assert.equal(elements.office.scrollBehavior, 'auto');
assert.equal(elements.RequestForm.listeners.submit, undefined, 'Client code must not replace the SQL-backed postback.');
console.log('PASS: choosing a meal fills and focuses the real request field without intercepting submission');

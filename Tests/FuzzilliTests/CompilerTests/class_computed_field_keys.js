if (typeof output === 'undefined') output = console.log;

// Computed keys of class fields are evaluated inside the class scope, so they can use private names.
let readX, readY;
class C1 {
  #x = 42;
  #y = "y";
  [(readX = (o) => o.#x, "a")] = 1;
  [(readY = function(o) { return o.#y; }, "b")];
}
const c1 = new C1();
output(readX(c1), readY(c1), c1.a, "b" in c1, c1.b);

// The class definition evaluation can be suspended in a key, before the private getter is usable.
function* makeClass() {
  let leaked;
  class C2 {
    get #p() { return "private getter"; }
    [(leaked = function(o) { return o.#p; }, yield leaked, "k")] = 1;
    static { output("static block"); }
  }
  output("class definition done");
  return C2;
}
const gen = makeClass();
const leaked = gen.next().value;
try {
  leaked({});
} catch (e) {
  output("before the class is complete:", e.constructor.name);
}
const C2 = gen.next().value;
output("after the class is complete:", leaked(new C2()), new C2().k);

// The same, but with a key that cannot be lifted as a single (comma) expression.
let helper;
function* makeClassWithComplexKey() {
  class C7 {
    [(helper = { m() { return "yielded from the key"; } }, yield helper.m(), "complex")] = 1;
  }
  return C7;
}
const gen2 = makeClassWithComplexKey();
output(gen2.next().value);
output(new (gen2.next().value)().complex);

// The keys are evaluated after the extends clause and before static blocks.
class C3 extends (output("extends"), Object) {
  [(output("key 1"), "k1")] = 1;
  static [(output("key 2"), "k2")] = 2;
  static { output("static block"); }
}
output(new C3().k1, C3.k2);

// Mixing computed field and method keys preserves their evaluation order.
class C4 {
  [(output("field key before the method"), "f")] = 1;
  [(output("method key"), "m")]() { return "method"; }
  [(output("field key after the method"), "g")] = 2;
}
const c4 = new C4();
output(c4.f, c4.m(), c4.g);

// Private names are lexically scoped, so they can also be used in functions defined inside of methods.
class C5 {
  #v = 10;
  arrow() { return (() => this.#v)(); }
  plain() {
    function read(o) { return o.#v; }
    return read(this);
  }
  callback() { return [1, 2].map(i => i + this.#v); }
}
const c5 = new C5();
output(c5.arrow(), c5.plain(), c5.callback());

// Keys can also await inside an async function.
let asyncHelper;
async function makeAsyncClass() {
  class C6 {
    [await Promise.resolve("awaitedKey")] = "awaited value";
    [(asyncHelper = { m() { return "complexAwaitedKey"; } }, await asyncHelper.m())] = "complex";
  }
  const c6 = new C6();
  return [c6.awaitedKey, c6.complexAwaitedKey];
}
makeAsyncClass().then(v => output(v));

// Stand-in for the hardened JavaScript check harness. The verdict is decided by host code from
// whether the check threw, so nothing the program prints or defines can stand in for it. The full
// harness adds the frozen helpers, named exports and async checks.
import type { CheckVerdict } from '@shimizu/hafa-runtime/protocol'
import type { JsDecodeContext } from '@shimizu/hafa-runtime/workers/javascript'
import type { QuickJSContext, QuickJSHandle } from 'quickjs-emscripten'
import type { AuthoredCheck } from '../workerHost'

export function javascriptHarness(check: AuthoredCheck) {
  let assert: QuickJSHandle | undefined
  return {
    prepare(vm: QuickJSContext) {
      assert = vm.unwrapResult(vm.evalCode(
        '((ErrorType) => (condition, message) => { if (!condition) throw new ErrorType(message ?? "Assertion failed") })(Error)', 'harness.js',
      ))
    },
    decode(vm: QuickJSContext, context: JsDecodeContext): CheckVerdict {
      const handles: QuickJSHandle[] = assert ? [assert] : []
      const failure = (error: unknown): CheckVerdict => ({ status: 'fail', message: String((error as { message?: unknown } | null)?.message ?? error) })
      try {
        if (context.outcome === 'timeout') return { status: 'timeout', message: 'Your program ran too long and was stopped.' }
        if (context.studentError !== null && !check.readsError) return { status: 'not_run', message: 'Not run: fix the error first' }
        context.resetDeadline()
        const callable = vm.evalCode(`(function (assert, output, source, error, exports) {\n${check.code}\n})`, 'check.js')
        if (callable.error) {
          handles.push(callable.error)
          return { status: 'error', message: "This check couldn't be read." }
        }
        handles.push(callable.value)
        const values = [context.stdout, context.source].map(text => vm.newString(text))
        const error = context.studentError === null ? vm.null : vm.newString(context.studentError)
        handles.push(...values, error)
        const call = vm.callFunction(callable.value, vm.undefined, [assert!, ...values, error, context.exports ?? vm.undefined])
        if (call.error) {
          handles.push(call.error)
          return failure(vm.dump(call.error))
        }
        handles.push(call.value)
        const drained = context.drainMicrotasks()
        return drained.error === undefined ? { status: 'pass', message: '' } : failure(drained.error)
      } finally {
        for (const handle of handles) if (handle.alive) handle.dispose()
      }
    },
  }
}

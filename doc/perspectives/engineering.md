# engineering

## Cares about

The cost of building the change and of keeping the code afterwards. A
rule the same on every platform lands in the core, not in a shell
(P001). Few dependencies between slices, and as a rule of thumb few
between the scopes inside one (folders, files, classes, methods):
complexity held in one scope is easy to manage, and complexity that
ripples through many is a sign the solution does not fit the problem.
Simple over clever: no very large files, few dependencies, one name
per concept used the same way everywhere. Docs say why a thing exists,
not how it works when the code already shows that, and stay few enough
to keep true. A mistake is found by a test on the host, not on a
device.

## Questions

1. Which slices, records (decisions, principles, traps) and wire or
   schema contracts does each option change or break?
2. Does the recommended option put a platform-independent rule in the
   core and only pixels and input in the shell?
3. Does the recommended option hold its complexity in one scope, or
   does it ripple through several files, slices or layers? Does it
   add a dependency, a large file or a second name for one concept?
4. Which test would fail if the recommended option were built wrong,
   and does it run on the host without a device?
5. What has to be documented, does it say why rather than how, and
   what would have to be undone to go back after it landed?

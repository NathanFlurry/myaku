# Gives way in the empty loops of a test that waits for another task to change a gate: `while x_get_gate(s) == 1u8 { () }`.
# On one scheduler such a loop never ends, since the other task gets no turn. Line numbers stay as they are.
/while [a-z_]*gate[a-z_]*\(.*\) [=!]= [01]u8 \{ \(\) \}/ { sub(/ \{ \(\) \}/, " { std.tasks.fiber_yield() }") }
{ print }

(module
  ;; Scratch: 1 MiB. Rows: 65535 x 16 bytes. Results: one-based u16 IDs.
  (memory (export "memory") 35)
  (global $rows (mut i32) (i32.const 0))
  (func (export "og_alloc") (param $len i32) (result i32)
    (if (i32.gt_u (local.get $len) (i32.const 1048576)) (then unreachable))
    (i32.const 0))
  (func (export "og_free") (param i32 i32))

  (func (export "build") (param $ptr i32) (param $len i32)
    (if (i32.or (i32.and (local.get $len) (i32.const 15))
                (i32.gt_u (local.get $len) (i32.const 1048560))) (then unreachable))
    (memory.copy (i32.const 1048576) (local.get $ptr) (local.get $len))
    (global.set $rows (i32.shr_u (local.get $len) (i32.const 4))))

  (func (export "replace") (param $ptr i32) (param $len i32) (param $start i32)
    (if (i32.or (i32.and (local.get $len) (i32.const 15))
                (i32.gt_u (local.get $start) (global.get $rows))) (then unreachable))
    (if (i32.gt_u (i32.shr_u (local.get $len) (i32.const 4))
                  (i32.sub (global.get $rows) (local.get $start))) (then unreachable))
    (memory.copy (i32.add (i32.const 1048576) (i32.shl (local.get $start) (i32.const 4)))
                 (local.get $ptr) (local.get $len)))

  (func $prefix (param $row i32) (param $query i32) (param $len i32) (result i32)
    (local $i i32)
    (loop $byte
      (if (i32.eq (local.get $i) (local.get $len)) (then (return (i32.const 1))))
      (if (i32.ne (i32.load8_u (i32.add (local.get $row) (local.get $i)))
                  (i32.load8_u (i32.add (local.get $query) (local.get $i))))
        (then (return (i32.const 0))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br $byte))
    (unreachable))

  (func $result-address (param $index i32) (result i32)
    (i32.add (i32.const 2097152) (i32.shl (local.get $index) (i32.const 1))))

  (func (export "scan") (param $query i32) (param $len i32) (result i32)
    (local $i i32) (local $count i32)
    (if (i32.gt_u (local.get $len) (i32.const 16)) (then (return (i32.const 0))))
    (block $done
      (loop $row
        (br_if $done (i32.eq (local.get $i) (global.get $rows)))
        (if (call $prefix
              (i32.add (i32.const 1048576) (i32.shl (local.get $i) (i32.const 4)))
              (local.get $query) (local.get $len))
          (then
            (i32.store16 (call $result-address (local.get $count))
                         (i32.add (local.get $i) (i32.const 1)))
            (local.set $count (i32.add (local.get $count) (i32.const 1)))))
        (local.set $i (i32.add (local.get $i) (i32.const 1)))
        (br $row)))
    (memory.fill (call $result-address (local.get $count)) (i32.const 0) (i32.const 48))
    (local.get $count))

  (func $pack (param $start i32) (result i64)
    (i64.and (i64.load (call $result-address (local.get $start))) (i64.const 0xffffffffffff)))

  (func (export "read_ids") (param $start i32) (result i64 i64 i64 i64 i64 i64 i64 i64)
    (call $pack (local.get $start))
    (call $pack (i32.add (local.get $start) (i32.const 3)))
    (call $pack (i32.add (local.get $start) (i32.const 6)))
    (call $pack (i32.add (local.get $start) (i32.const 9)))
    (call $pack (i32.add (local.get $start) (i32.const 12)))
    (call $pack (i32.add (local.get $start) (i32.const 15)))
    (call $pack (i32.add (local.get $start) (i32.const 18)))
    (call $pack (i32.add (local.get $start) (i32.const 21)))))

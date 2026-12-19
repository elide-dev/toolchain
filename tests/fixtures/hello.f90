! Copyright the Elide Toolchain contributors.
! SPDX-License-Identifier: Apache-2.0 OR MIT
program hello
  use, intrinsic :: iso_c_binding
  integer(c_int) :: x
  x = 42
  if (x == 42) then
    print '(A)', 'flang-ok'
  end if
end program hello

; Original diagnostic shader. Each draw paints RT0 magenta and RT1 white.
source_filename = "s21_aegir_flat"
target triple = "air64-apple-ios16.0.0"

define <{ <4 x float>, float }> @s21_aegir_flat() {
  ret <{ <4 x float>, float }> <{ <4 x float> <float 1.0, float 0.0, float 1.0, float 1.0>, float 1.0 }>
}

!air.fragment = !{!0}
!0 = !{ptr @s21_aegir_flat, !1, !4}
!1 = !{!2, !3}
!2 = !{!"air.render_target", i32 0, i32 0, !"air.arg_type_name", !"float4", !"air.arg_name", !"color"}
!3 = !{!"air.render_target", i32 1, i32 0, !"air.arg_type_name", !"float", !"air.arg_name", !"second"}
!4 = !{}

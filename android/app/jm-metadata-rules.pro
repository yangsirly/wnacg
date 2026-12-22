# SDK records can be accessed reflectively by JSON adapters. Do not keep the whole SDK.
-keepattributes Signature,InnerClasses,EnclosingMethod,RuntimeVisibleAnnotations,AnnotationDefault
-keep class io.github.jukomu.jmcomic.api.model.** { *; }
# ServiceLoader platform providers are discovered from META-INF/services by R8.
# Do not suppress missing desktop classes globally; central release QA must validate reachability.

package beadshx.identity;

/** Resolves the actor and human owner used by read and write commands. */
interface ActorPort {
	function resolve(explicit:String):String;
	function resolveOwner():String;
}

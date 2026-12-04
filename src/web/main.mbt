fn main {
  let args = @env.args()
  if args.length() < 2 {
    println("{\"error\":\"usage: moongit-web parse HEX [sha1|sha256] | moongit-web-v2 inspect|graph|pack ...\"}")
    return
  }
  match args[1] {
    "parse" => run_parse_legacy(args)
    "moongit-web-v2" => {
      if args.length() < 3 {
        println("{\"error\":\"missing moongit-web-v2 command\"}")
        return
      }
      match args[2] {
        "inspect" => run_inspect(args)
        "graph" => run_graph(args)
        "pack" => run_pack(args)
        _ => println("{\"error\":\"unknown moongit-web-v2 command\"}")
      }
    }
    _ => println("{\"error\":\"unknown command\"}")
  }
}

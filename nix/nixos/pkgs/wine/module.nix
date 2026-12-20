{ localPkgs, ... }:

{
  users.users.lu5je0.packages = [ localPkgs.wine ];

  # NTFS 上的 Windows 程序可直接执行。按文件头匹配，避免接管 winegcc 生成的 .exe 启动脚本。
  boot.binfmt.registrations.wine = {
    recognitionType = "magic";
    magicOrExtension = "MZ";
    interpreter = "${localPkgs.wine}/bin/wine";
  };
}

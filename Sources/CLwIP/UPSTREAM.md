# CLwIP

lwIP（https://savannah.nongnu.org/projects/lwip/）的源码，作为 UIPSecKit 隧道内层的用户态 TCP/IP 栈。

- 版本：STABLE-2_2_1_RELEASE，提交 `77dcd25a72509eb83f72b033d219b1d40cd8eb95`（2025-02-05）。
- 许可：BSD（`COPYING`，各文件头部保留原声明）。
- 只拷了用得到的：`src/core/*.c` 里的 def / inet_chksum / init / ip / mem / memp / netif / pbuf / raw / stats / sys /
  tcp / tcp_in / tcp_out / timeouts / udp，`src/core/ipv4/` 的 ip4 / ip4_addr / ip4_frag / icmp，`src/include` 下的
  `lwip/`（去掉 `apps/`）与 `netif/` 头文件。拷过来的文件一个字没改。
- 我们自己写的：`include/lwipopts.h`（配置）、`include/arch/cc.h`（平台）、`src/port/sys_arch.c`（时钟、断言出口）、
  `include/clwip.h` 与 `include/module.modulemap`（给 Swift 的接口）。

升级：从新的 release tag 重新拷上面这些文件（`git diff --no-index` 对一遍旧版），核 `MANIFEST.sha256`，跑
`swift test --filter UIPSecKitTests`。lwIP 的全局状态一个进程只有一份，所有调用都要在 `LwIPStack` 那条线程上。

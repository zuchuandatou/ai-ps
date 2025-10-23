import SwiftUI

// Models remain the same...
struct Conversation: Identifiable {
    let id = UUID()
    var rect: CGRect
    var messages: [Message]
    var imageVersion: UIImage
    var isSaved: Bool = false
}

struct Message: Identifiable {
    let id = UUID()
    let role: String
    let content: String
}

struct ImageModifierView: View {
    
    @EnvironmentObject var userVM: UserViewModel
    
    var originalImage: UIImage
    var imageID: String

    @State private var selectedRect: CGRect? = nil
    @State private var modifiedImages: [UIImage] = []
    @State private var history: [UIImage] = []
    @State private var conversations: [Conversation] = []
    @State private var activeConversationID: UUID? {
        didSet {
            showingExpandedConversation = activeConversationID != nil
            if oldValue != activeConversationID {
                currentPrompt = ""
                editError = nil
            }
        }
    }
    
    @State private var currentTab: Int = 0
    
    @State private var showingCloseConfirmation: Bool = false
    @State private var conversationToCloseID: UUID?
    @State private var showingExpandedConversation: Bool = false
    
    @State private var isEditing: Bool = false
    @State private var editError: String?
    
    @State private var imageContainerSize: CGSize = .zero
    
    @State private var currentPrompt: String = ""
    
    // Initializers
    init(image: UIImage, imageID: String) {
        self.originalImage = image
        self.imageID = imageID
        self._modifiedImages = State(initialValue: [image])
    }
    
    init() {
        let defaultImage = UIImage(systemName: "photo")!
        self.originalImage = defaultImage
        self.imageID = "preview-id-123"
        self._modifiedImages = State(initialValue: [defaultImage])
    }

    // Main Body
    var body: some View {
        TabView(selection: $currentTab) {
            // --- HOME TAB ---
            VStack {
                Spacer(minLength: 0)

                if !conversations.isEmpty && !showingExpandedConversation {
                    conversationBar
                }
                
                GeometryReader { geometry in
                    imageEditingArea
                        .onAppear { imageContainerSize = geometry.size }
                        .onChange(of: geometry.size) { _, newSize in imageContainerSize = newSize }
                }
                .frame(maxHeight: 400)
                .padding(.horizontal)

                if let activeID = activeConversationID,
                   let index = conversations.firstIndex(where: { $0.id == activeID }) {
                    conversationBox(conversationBinding: $conversations[index], promptText: $currentPrompt)
                }

                if !history.isEmpty && activeConversationID == nil {
                    Button("Undo Last Step (Global)") { undoLastStep() }.padding()
                }
                Spacer(minLength: 0)
            }
            .tabItem { Label("Home", systemImage: "house") }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .tag(0)

            // --- DASHBOARD TAB ---
            DashboardView()
                .environmentObject(userVM)
                .tabItem { Label("Dashboard", systemImage: "rectangle.stack") }
                .tag(1)
        }
        .navigationTitle(currentTab == 0 ? "Modify Image" : "Dashboard")
        .toolbar {
            if currentTab == 0 {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        if let finalImage = modifiedImages.last {
                            userVM.addImageToDashboard(finalImage)
                            currentTab = 1
                        }
                    } label: {
                        Label("Save to Dashboard", systemImage: "square.and.arrow.down.on.square")
                    }
                }
            }
        }
        .confirmationDialog("Close Conversation", isPresented: $showingCloseConfirmation, presenting: conversationToCloseID) { id in
            Button("Save and Close") {
                if let index = conversations.firstIndex(where: { $0.id == id }) { saveAndCloseConversation(at: index) }
            }
            Button("Discard and Close", role: .destructive) {
                if let index = conversations.firstIndex(where: { $0.id == id }) { discardAndCloseConversation(at: index) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { id in
            Text("Do you want to save changes to this conversation before closing?")
        }
    } // End of body Var

    // --- SUBVIEWS ---
    
    private var imageEditingArea: some View {
        ZStack {
            Image(uiImage: modifiedImages.last ?? originalImage)
                .resizable()
                .scaledToFit()
                .background(Color.gray.opacity(0.1))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if activeConversationID == nil {
                                selectedRect = CGRect(origin: value.startLocation, size: CGSize(width: value.location.x - value.startLocation.x, height: value.location.y - value.startLocation.y))
                            }
                        }
                        .onEnded { value in
                            if activeConversationID == nil, var rect = selectedRect {
                                rect = rect.standardized
                                if rect.width > 5 && rect.height > 5 {
                                    let newConversation = Conversation(rect: rect, messages: [], imageVersion: modifiedImages.last ?? originalImage, isSaved: false)
                                    conversations.append(newConversation)
                                    activeConversationID = newConversation.id
                                }
                                selectedRect = nil
                            }
                        }
                )
            
            if let rect = selectedRect, activeConversationID == nil {
                Rectangle().path(in: rect.standardized).stroke(Color.blue, lineWidth: 2)
            }
            
            ForEach(conversations) { convo in
                Rectangle()
                    .path(in: convo.rect)
                    .stroke(activeConversationID == convo.id ? Color.blue : Color.red, lineWidth: 2)
                    .onTapGesture {
                        if convo.id != activeConversationID { activateConversation(id: convo.id) }
                    }
            }
        }
        .background(Color.black.opacity(0.05))
        .cornerRadius(10)
    } // End of imageEditingArea Var

    private var conversationBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(conversations.filter { $0.id != activeConversationID }) { convo in
                    HStack {
                        Button { activateConversation(id: convo.id) } label: {
                            Text("Convo \( (conversations.firstIndex(where: { $0.id == convo.id }) ?? -1) + 1)")
                                .padding(.vertical, 5).padding(.horizontal, 10)
                                .background(Color.accentColor.opacity(0.2)).cornerRadius(5)
                        }.buttonStyle(.plain)
                        Button {
                            conversationToCloseID = convo.id
                            showingCloseConfirmation = true
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.gray)
                        }.buttonStyle(.plain)
                    }
                    .padding(2)
                    .background(RoundedRectangle(cornerRadius: 7).stroke(Color.gray.opacity(0.5), lineWidth: 1))
                }
            }.padding(.horizontal)
        }.frame(height: 50)
    } // End of conversationBar Var

    private func conversationBox(conversationBinding: Binding<Conversation>, promptText: Binding<String>) -> some View {
        let conversation = conversationBinding.wrappedValue

        return VStack(alignment: .leading, spacing: 8) {
            // Top Bar
            HStack {
                Text("Conversation for Area \( (conversations.firstIndex(where: { $0.id == conversation.id }) ?? -1) + 1)")
                    .font(.headline)
                Spacer()
                Button("Save") { saveConversation(id: conversation.id) }
                Button {
                    conversationToCloseID = conversation.id
                    showingCloseConfirmation = true
                } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.red) }
            }.padding(.horizontal)
            
            // Messages Area
            ScrollViewReader { scrollProxy in
                 ScrollView {
                     VStack(alignment: .leading, spacing: 8) {
                         ForEach(conversation.messages) { msg in
                             HStack(alignment: .top) {
                                 Text("\(msg.role.capitalized):").bold().frame(width: 60, alignment: .leading)
                                 Text(msg.content).frame(maxWidth: .infinity, alignment: .leading)
                             }
                             .id(msg.id)
                         }
                     }
                     .padding(.horizontal)
                     .padding(.vertical, 8)
                 }
                 .frame(maxWidth: .infinity, maxHeight: .infinity)
                 .onChange(of: conversation.messages.count) { _, _ in
                      if let lastMessage = conversation.messages.last {
                           withAnimation {
                                scrollProxy.scrollTo(lastMessage.id, anchor: .bottom)
                           }
                      }
                 }
                 // Moved Revert Button outside ScrollView
            }
            Button("Revert to Area's Initial Image") {
                 if let convoIndex = conversations.firstIndex(where: { $0.id == conversation.id }) {
                     modifiedImages = [conversations[convoIndex].imageVersion]
                     history = []
                 }
             }.padding(.horizontal).padding(.bottom, 4) // Added padding

            Divider()

            // Input Area
            VStack(spacing: 4) {
                 HStack {
                     TextField("Type your instruction...", text: promptText)
                         .textFieldStyle(RoundedBorderTextFieldStyle())
                         .onSubmit {
                             print("DEBUG: onSubmit triggered.")
                             let currentText = promptText.wrappedValue
                             print("DEBUG: onSubmit - currentText: '\(currentText)'")
                             print("DEBUG: onSubmit - isEditing: \(isEditing)")
                             if !currentText.isEmpty && !isEditing {
                                 print("DEBUG: onSubmit - Conditions met.")
                                 sendInstruction(currentText, for: conversationBinding)
                                 promptText.wrappedValue = ""
                                 print("DEBUG: onSubmit - Cleared promptText.")
                             } else {
                                 print("DEBUG: onSubmit - Conditions NOT met.")
                             }
                         }
                     
                     if isEditing {
                         ProgressView().padding(.horizontal, 5)
                     } else {
                         Button("Send") {
                             print("DEBUG: Send Button tapped.")
                             let currentText = promptText.wrappedValue
                             print("DEBUG: Send Button - currentText: '\(currentText)'")
                             print("DEBUG: Send Button - isEditing: \(isEditing)")
                             if !currentText.isEmpty && !isEditing {
                                 sendInstruction(currentText, for: conversationBinding)
                                 promptText.wrappedValue = ""
                                 print("DEBUG: Send Button - Cleared promptText.")
                             } else {
                                 print("DEBUG: Send Button - Conditions NOT met.")
                             }
                         }
                         .disabled(promptText.wrappedValue.isEmpty || isEditing)
                     }
                 } // End Input HStack
                 
                 if let error = editError {
                     Text(error)
                         .foregroundColor(.red).font(.caption).multilineTextAlignment(.leading)
                         .padding(.horizontal, 4)
                 }
            } // End Input VStack
            .padding(.horizontal)
            .padding(.vertical, 8)
            
        } // End Main VStack for conversationBox
        .background(Color.white)
        .cornerRadius(10)
        .shadow(radius: 5)
        .padding(.horizontal)
        .frame(height: 250)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    } // End of conversationBox Func

    // MARK: - Helper Functions

    private func sendInstruction(_ instruction: String, for conversationBinding: Binding<Conversation>) {
        guard !isEditing else { return }
        
        isEditing = true
        editError = nil
        
        conversationBinding.wrappedValue.messages.append(Message(role: "user", content: instruction))
        print("DEBUG: Added user message to UI.")
        
        Task {
            defer {
                isEditing = false
                print("DEBUG: defer block executed, isEditing = \(isEditing)")
            }

            do {
                print("DEBUG: Starting API call (editPhoto)...")
                let scaledRect = convertViewRectToImageRect(
                    viewRect: conversationBinding.wrappedValue.rect,
                    originalImageSize: originalImage.size,
                    containerViewSize: imageContainerSize
                )
                print("DEBUG: Calculated scaledRect: \(scaledRect)")

                if let (newImage, summary) = try await userVM.editPhoto(imageID: self.imageID, instruction: instruction, selectedRect: scaledRect) {
                    print("DEBUG: API call successful.")
                    withAnimation {
                        if let currentDisplayImage = modifiedImages.last {
                            history.append(currentDisplayImage)
                        }
                        modifiedImages.append(newImage)
                        conversationBinding.wrappedValue.messages.append(Message(role: "ai", content: summary))
                        conversationBinding.wrappedValue.isSaved = false
                        print("DEBUG: Updated UI with new image and AI message.")
                    }
                } else {
                    print("DEBUG: API call returned nil result.")
                    editError = "Failed to get an edited image or summary from the API."
                    if conversationBinding.wrappedValue.messages.last?.role == "user" {
                        conversationBinding.wrappedValue.messages.removeLast()
                    }
                }
            } catch {
                print("DEBUG: API call caught error: \(error)")
                print("❌ Error during image editing: \(error.localizedDescription)")
                editError = "Error: \(error.localizedDescription). Please try again."
                if conversationBinding.wrappedValue.messages.last?.role == "user" {
                    conversationBinding.wrappedValue.messages.removeLast()
                }
            }
            print("DEBUG: Task body finished (before defer).")
        }
    } // End of sendInstruction Func

    private func activateConversation(id: UUID) {
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            if let currentActiveID = activeConversationID,
               let currentActiveIndex = conversations.firstIndex(where: { $0.id == currentActiveID }) {
                conversations[currentActiveIndex].imageVersion = modifiedImages.last ?? originalImage
                conversations[currentActiveIndex].isSaved = true
            }
            activeConversationID = id
            showingExpandedConversation = true
            modifiedImages = [conversations[index].imageVersion]
            history = []
            editError = nil
        }
    } // End of activateConversation Func

    private func saveConversation(id: UUID) {
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            conversations[index].imageVersion = modifiedImages.last ?? originalImage
            conversations[index].isSaved = true
            print("Conversation \(id) saved.")
        }
    } // End of saveConversation Func

    private func saveAndCloseConversation(at index: Int) {
        conversations[index].imageVersion = modifiedImages.last ?? originalImage
        conversations[index].isSaved = true
        activeConversationID = nil
        conversationToCloseID = nil
        modifiedImages = [originalImage]
        history = []
        editError = nil
    } // End of saveAndCloseConversation Func

    private func discardAndCloseConversation(at index: Int) {
        activeConversationID = nil
        conversationToCloseID = nil
        modifiedImages = [originalImage]
        history = []
        editError = nil
    } // End of discardAndCloseConversation Func

    private func undoLastStep() {
        if let activeID = activeConversationID,
           let index = conversations.firstIndex(where: { $0.id == activeID }) {
            if let lastHistoryImage = history.popLast() {
                modifiedImages = [lastHistoryImage]
            } else {
                modifiedImages = [conversations[index].imageVersion]
            }
            if conversations[index].messages.count >= 2 {
                conversations[index].messages.removeLast()
                conversations[index].messages.removeLast()
            } else if conversations[index].messages.count == 1 {
                conversations[index].messages.removeLast()
            }
        } else {
            if let lastHistoryImage = history.popLast() {
                modifiedImages = [lastHistoryImage]
            } else {
                modifiedImages = [originalImage]
            }
        }
        print("Undo successful. Current modifiedImages count: \(modifiedImages.count)")
    } // End of undoLastStep Func

    private func convertViewRectToImageRect(viewRect: CGRect, originalImageSize: CGSize, containerViewSize: CGSize) -> CGRect {
        guard containerViewSize.width > 0, containerViewSize.height > 0 else {
             print("⚠️ Warning: containerViewSize is zero in convertViewRectToImageRect. Returning zero rect.")
             return .zero
        }
        
        let imageAspect = originalImageSize.width / originalImageSize.height
        let viewAspect = containerViewSize.width / containerViewSize.height
        var scaledImageSize: CGSize
        var imageOffset: CGPoint = .zero

        if imageAspect > viewAspect {
            scaledImageSize = CGSize(width: containerViewSize.width, height: containerViewSize.width / imageAspect)
            imageOffset.y = (containerViewSize.height - scaledImageSize.height) / 2
        } else {
            scaledImageSize = CGSize(width: containerViewSize.height * imageAspect, height: containerViewSize.height)
            imageOffset.x = (containerViewSize.width - scaledImageSize.width) / 2
        }
        
        guard scaledImageSize.width > 0, scaledImageSize.height > 0 else {
             print("⚠️ Warning: scaledImageSize is zero in convertViewRectToImageRect. Returning zero rect.")
             return .zero
        }

        let xScale = originalImageSize.width / scaledImageSize.width
        let yScale = originalImageSize.height / scaledImageSize.height

        let imageRect = CGRect(
            x: (viewRect.origin.x - imageOffset.x) * xScale,
            y: (viewRect.origin.y - imageOffset.y) * yScale,
            width: viewRect.size.width * xScale,
            height: viewRect.size.height * yScale
        )
        return imageRect.standardized
    } // End of convertViewRectToImageRect Func

} // <<<--- THIS IS LIKELY THE MISPLACED BRACE THAT SHOULD BE AT THE VERY END

#Preview {
    NavigationStack {
        ImageModifierView(image: UIImage(systemName: "photo")!, imageID: "preview-123")
            .environmentObject(UserViewModel())
    }
}
// ❌ Potential extra brace might be here or one missing before the end of the struct
